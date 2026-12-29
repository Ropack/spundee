using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using OpenIddict.Abstractions;
using Spundee.Server.Blobs;
using Spundee.Server.Configuration;

namespace Spundee.Server.Backups;

/// <summary>What a restore wrote and checked.</summary>
public sealed record RestoreResult(
    string SnapshotDirectory,
    BackupManifest Manifest,
    IReadOnlyDictionary<string, long> TableRowCounts,
    int Blobs,
    int KeyRingFiles,
    int RevokedTokens,
    int RevokedAuthorizations);

/// <summary>
/// Restores a snapshot into an empty data folder and checks it (ADR-0024): the database's SHA-256
/// and <c>PRAGMA integrity_check</c>, every table's row count against the manifest, and every
/// attachment's SHA-256 against its name. Then it revokes every OAuth token and authorization in
/// the restored database: the snapshot does not know what was revoked after it was taken.
/// </summary>
public static class BackupRestorer
{
    private const int BufferSize = 81920;

    /// <summary>
    /// The snapshot folder of <paramref name="path"/>: the path itself when it is a snapshot, or
    /// the newest snapshot when it is a backup target.
    /// </summary>
    public static string ResolveSnapshot(string path)
    {
        path = Path.GetFullPath(path);
        if (File.Exists(Path.Combine(path, BackupLayout.ObjectsFile)))
        {
            return path;
        }

        var snapshots = BackupWriter.ListSnapshots(Path.Combine(path, BackupLayout.SnapshotsFolder));
        if (snapshots.Count == 0)
        {
            throw new InvalidOperationException($"{path} is neither a backup snapshot nor a backup folder with snapshots.");
        }

        return snapshots.Last().Value;
    }

    /// <summary>Whether the snapshot is encrypted (and so needs the private key).</summary>
    public static bool IsEncrypted(string snapshotDirectory) =>
        File.Exists(Path.Combine(snapshotDirectory, BackupLayout.ManifestFile + BackupLayout.EncryptedSuffix));

    public static async Task<RestoreResult> RestoreAsync(
        string snapshotDirectory, string dataDirectory, RSA? privateKey, CancellationToken cancellationToken)
    {
        snapshotDirectory = Path.GetFullPath(snapshotDirectory);
        var paths = new ServerPaths(Path.GetFullPath(dataDirectory));
        if (File.Exists(paths.DatabaseFile)
            || (Directory.Exists(paths.BlobDirectory) && Directory.EnumerateFileSystemEntries(paths.BlobDirectory).Any())
            || (Directory.Exists(paths.KeyRingDirectory) && Directory.EnumerateFileSystemEntries(paths.KeyRingDirectory).Any()))
        {
            throw new InvalidOperationException(
                $"The data folder {paths.DataDirectory} is not empty. Restore into an empty folder (stop the server and move the old data away first).");
        }

        var encrypted = IsEncrypted(snapshotDirectory);
        if (encrypted && privateKey is null)
        {
            throw new InvalidOperationException("The snapshot is encrypted; the backup private key is needed.");
        }

        // A given key means the backup is expected to be encrypted to it: a plain snapshot in an
        // encrypted backup folder may have been planted by someone who can write the folder.
        if (!encrypted && privateKey is not null)
        {
            throw new InvalidDataException(
                "The snapshot is not encrypted, but a private key was given. Refusing it: backups encrypted to that key " +
                "are never plain. Restore it without --private-key only if you know the folder held plain backups.");
        }

        var manifest = await ReadManifestAsync(snapshotDirectory, privateKey, cancellationToken);
        if (manifest.Encrypted != encrypted
            || (privateKey is not null && manifest.KeyId != BackupEncryption.KeyId(privateKey))
            || (privateKey is null && manifest.KeyId is not null))
        {
            throw new InvalidDataException("The manifest's encryption and key id do not match the snapshot and the given key.");
        }

        var keyRingFolderExisted = Directory.Exists(paths.KeyRingDirectory);
        var blobFolderExisted = Directory.Exists(paths.BlobDirectory);
        var restoring = paths.DatabaseFile + ".restoring";
        var temp = Path.Combine(paths.DataDirectory, "restore-tmp");
        try
        {
            Directory.CreateDirectory(paths.DataDirectory);
            return await RestoreCheckedAsync(snapshotDirectory, paths, privateKey, manifest, restoring, temp, cancellationToken);
        }
        catch
        {
            // Leave the folder as empty as it was, so a retry is not refused.
            DeleteIfExists(restoring);
            DeleteIfExists(restoring + "-journal");
            DeleteFolder(temp);
            if (!blobFolderExisted)
            {
                DeleteFolder(paths.BlobDirectory);
            }
            else
            {
                EmptyFolder(paths.BlobDirectory);
            }

            if (!keyRingFolderExisted)
            {
                DeleteFolder(paths.KeyRingDirectory);
            }
            else
            {
                EmptyFolder(paths.KeyRingDirectory);
            }

            throw;
        }
    }

    private static async Task<RestoreResult> RestoreCheckedAsync(
        string snapshotDirectory,
        ServerPaths paths,
        RSA? key,
        BackupManifest manifest,
        string restoring,
        string temp,
        CancellationToken cancellationToken)
    {
        var suffix = key is null ? string.Empty : BackupLayout.EncryptedSuffix;

        // Database: written under a temporary name, renamed after every check passed.
        var (dbSha, dbSize) = await ReadFileAsync(
            Path.Combine(snapshotDirectory, manifest.Database.Name), restoring, key, cancellationToken);
        if (dbSha != manifest.Database.Sha256 || dbSize != manifest.Database.SizeBytes)
        {
            throw new InvalidDataException("The restored database does not match the SHA-256 in the manifest.");
        }

        await CheckIntegrityAsync(restoring, cancellationToken);
        var counts = await BackupWriter.CountRowsAsync(restoring, cancellationToken);
        if (!counts.OrderBy(c => c.Key, StringComparer.Ordinal).SequenceEqual(
            manifest.TableRowCounts.OrderBy(c => c.Key, StringComparer.Ordinal)))
        {
            throw new InvalidDataException("The restored database's row counts differ from the manifest.");
        }

        // Attachments: through the blob store, which hashes the content again.
        var blobStore = new FolderBlobStore(paths.BlobDirectory);
        var blobSource = Path.GetFullPath(Path.Combine(snapshotDirectory, "..", "..", BackupLayout.BlobsFolder));
        Directory.CreateDirectory(temp);
        foreach (var blob in manifest.Blobs)
        {
            var plain = Path.Combine(temp, blob.Sha256);
            await ReadFileAsync(Path.Combine(blobSource, blob.StoredPath), plain, key, cancellationToken);
            BlobInfo stored;
            await using (var input = File.OpenRead(plain))
            {
                stored = await blobStore.PutAsync(input, cancellationToken);
            }

            File.Delete(plain);
            if (stored.Sha256 != blob.Sha256 || stored.SizeBytes != blob.SizeBytes)
            {
                throw new InvalidDataException($"The attachment {blob.Sha256} does not match its hash after restore.");
            }
        }

        Directory.Delete(temp, recursive: true);

        // Key ring: readable only with the Data Protection certificate (server/README.md, Secrets).
        if (manifest.KeyRingFiles.Count > 0)
        {
            Directory.CreateDirectory(paths.KeyRingDirectory);
        }

        foreach (var file in manifest.KeyRingFiles)
        {
            var (sha256, size) = await ReadFileAsync(
                Path.Combine(snapshotDirectory, BackupLayout.KeysFolder, file.Name + suffix),
                Path.Combine(paths.KeyRingDirectory, file.Name),
                key,
                cancellationToken);
            if (sha256 != file.Sha256 || size != file.SizeBytes)
            {
                throw new InvalidDataException($"The key ring file {file.Name} does not match the SHA-256 in the manifest.");
            }
        }

        // Before the rename, so a database with live tokens never gets the name the server opens.
        var (tokens, authorizations) = await RevokeSignInsAsync(restoring, cancellationToken);
        File.Move(restoring, paths.DatabaseFile);
        return new RestoreResult(
            snapshotDirectory, manifest, counts, manifest.Blobs.Count, manifest.KeyRingFiles.Count, tokens, authorizations);
    }

    /// <summary>
    /// Marks every OAuth token and authorization as revoked, so a token revoked (or redeemed) after
    /// the snapshot does not work again and every client signs in again. Returns the rows changed.
    /// </summary>
    private static async Task<(int Tokens, int Authorizations)> RevokeSignInsAsync(
        string databaseFile, CancellationToken cancellationToken)
    {
        await using var connection = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = databaseFile,
            Mode = SqliteOpenMode.ReadWrite,
            Pooling = false,
        }.ToString());
        await connection.OpenAsync(cancellationToken);
        await using var transaction = (SqliteTransaction)await connection.BeginTransactionAsync(cancellationToken);
        var tokens = await RevokeAllAsync(
            transaction, "OpenIddictTokens", "UPDATE OpenIddictTokens SET Status = $revoked WHERE Status IS NOT $revoked", cancellationToken);
        var authorizations = await RevokeAllAsync(
            transaction, "OpenIddictAuthorizations", "UPDATE OpenIddictAuthorizations SET Status = $revoked WHERE Status IS NOT $revoked", cancellationToken);
        await transaction.CommitAsync(cancellationToken);
        return (tokens, authorizations);
    }

    private static async Task<int> RevokeAllAsync(
        SqliteTransaction transaction, string table, string update, CancellationToken cancellationToken)
    {
        await using var command = transaction.Connection!.CreateCommand();
        command.Transaction = transaction;

        // A snapshot from before sign-in (ADR-0025) has no OAuth tables; the server adds them at start.
        command.CommandText = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = $table";
        command.Parameters.AddWithValue("$table", table);
        if ((long)(await command.ExecuteScalarAsync(cancellationToken))! == 0)
        {
            return 0;
        }

        command.Parameters.Clear();
#pragma warning disable CA2100 // The statements are the two constants above.
        command.CommandText = update;
#pragma warning restore CA2100
        command.Parameters.AddWithValue("$revoked", OpenIddictConstants.Statuses.Revoked);
        return await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static void DeleteIfExists(string file)
    {
        if (File.Exists(file))
        {
            File.Delete(file);
        }
    }

    private static void DeleteFolder(string folder)
    {
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    private static void EmptyFolder(string folder)
    {
        foreach (var entry in Directory.EnumerateFileSystemEntries(folder).ToList())
        {
            if (Directory.Exists(entry))
            {
                Directory.Delete(entry, recursive: true);
            }
            else
            {
                File.Delete(entry);
            }
        }
    }

    public static async Task<BackupManifest> ReadManifestAsync(
        string snapshotDirectory, RSA? privateKey, CancellationToken cancellationToken)
    {
        byte[] json;
        if (privateKey is null)
        {
            json = await File.ReadAllBytesAsync(Path.Combine(snapshotDirectory, BackupLayout.ManifestFile), cancellationToken);
        }
        else
        {
            await using var input = File.OpenRead(Path.Combine(snapshotDirectory, BackupLayout.ManifestFile + BackupLayout.EncryptedSuffix));
            using var output = new MemoryStream();
            await BackupEncryption.DecryptAsync(input, output, privateKey, cancellationToken);
            json = output.ToArray();
        }

        var manifest = JsonSerializer.Deserialize<BackupManifest>(json, BackupManifest.JsonOptions)
            ?? throw new InvalidDataException("Empty backup manifest.");
        if (manifest.FormatVersion != BackupManifest.CurrentFormatVersion)
        {
            throw new InvalidDataException($"Unsupported backup format version {manifest.FormatVersion}.");
        }

        if (Path.GetFileName(manifest.Database.Name) != manifest.Database.Name
            || manifest.Blobs.Any(b => !IsSafeStoredPath(b.StoredPath) || !IsSha256(b.Sha256))
            || manifest.KeyRingFiles.Any(k => Path.GetFileName(k.Name) != k.Name
                || !k.Name.EndsWith(".xml", StringComparison.OrdinalIgnoreCase) || !IsSha256(k.Sha256)))
        {
            throw new InvalidDataException("The backup manifest has invalid file names.");
        }

        return manifest;
    }

    private static bool IsSha256(string value) => value.Length == 64 && value.All(char.IsAsciiHexDigitLower);

    // "<2 hex>/<hex name>[.enc]": nothing that could leave the blobs folder.
    private static bool IsSafeStoredPath(string path)
    {
        var parts = path.Split('/');
        if (parts.Length != 2 || parts[0].Length != 2)
        {
            return false;
        }

        var name = parts[1].EndsWith(BackupLayout.EncryptedSuffix, StringComparison.Ordinal)
            ? parts[1][..^BackupLayout.EncryptedSuffix.Length]
            : parts[1];
        return IsSha256(name) && name.StartsWith(parts[0], StringComparison.Ordinal);
    }

    private static async Task CheckIntegrityAsync(string databaseFile, CancellationToken cancellationToken)
    {
        await using var connection = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = databaseFile,
            Mode = SqliteOpenMode.ReadOnly,
            Pooling = false,
        }.ToString());
        await connection.OpenAsync(cancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = "PRAGMA integrity_check";
        var result = (string?)await command.ExecuteScalarAsync(cancellationToken);
        if (result != "ok")
        {
            throw new InvalidDataException($"The restored database fails the integrity check: {result}");
        }
    }

    /// <summary>Copies (or decrypts) a backup file to a new file; returns SHA-256 and size of the plaintext.</summary>
    private static async Task<(string Sha256, long Size)> ReadFileAsync(
        string source, string destination, RSA? privateKey, CancellationToken cancellationToken)
    {
        await using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read, BufferSize, useAsync: true))
        await using (var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None, BufferSize, useAsync: true))
        {
            if (privateKey is null)
            {
                await input.CopyToAsync(output, BufferSize, cancellationToken);
            }
            else
            {
                await BackupEncryption.DecryptAsync(input, output, privateKey, cancellationToken);
            }
        }

        await using var check = new HashingStream(File.OpenRead(destination));
        await check.CopyToAsync(Stream.Null, cancellationToken);
        return (check.FinishHash(), check.BytesRead);
    }
}
