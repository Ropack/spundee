using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using Spundee.Server.Configuration;

namespace Spundee.Server.Backups;

/// <summary>Result of a backup run: the new snapshot, or null when the run was skipped.</summary>
public sealed record BackupResult(
    string? SnapshotDirectory,
    BackupManifest? Manifest,
    int NewBlobFiles,
    IReadOnlyList<string> DeletedSnapshots)
{
    public bool Skipped => SnapshotDirectory is null;
}

/// <summary>
/// Writes a snapshot of the server data into a backup target (ADR-0024): a consistent copy of the
/// SQLite database made with <c>VACUUM INTO</c> (never a file copy of a WAL database), the
/// attachments not yet in the target, and the Data Protection key ring. Then it applies the
/// rotation and deletes attachment copies no kept snapshot references.
/// </summary>
/// <remarks>
/// Layout of a target:
/// <code>
/// spundee-backup.json            target marker (encrypted or not, key id)
/// snapshots/&lt;yyyyMMddTHHmmssZ&gt;/  manifest.json[.enc], objects.txt, spundee.db[.enc], keys/*.xml[.enc]
/// blobs/&lt;2 hex&gt;/&lt;name&gt;           attachments, shared by all snapshots, written once
/// </code>
/// A snapshot is written into <c>snapshots/.partial-&lt;name&gt;</c> and renamed when complete, so
/// an interrupted run leaves nothing that looks like a snapshot. Plaintext never touches the
/// target when encryption is on: the database copy is made in the (private) data folder.
/// </remarks>
public sealed partial class BackupWriter(ServerPaths paths, TimeProvider time, ILogger<BackupWriter> logger)
{
    private const int BufferSize = 81920;

    /// <summary>Makes a snapshot in <paramref name="target"/>, encrypted to <paramref name="publicKey"/> when given.</summary>
    /// <param name="force">Run even if the newest snapshot is younger than <see cref="BackupSettings.SkipIfNewerThan"/>.</param>
    public async Task<BackupResult> CreateAsync(
        string target, RSA? publicKey, BackupSettings settings, bool force, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(target);
        ArgumentNullException.ThrowIfNull(settings);
        target = Path.GetFullPath(target);
        CheckTargetOutsideData(target);
        if (!File.Exists(paths.DatabaseFile))
        {
            throw new InvalidOperationException($"No database at {paths.DatabaseFile}.");
        }

        var snapshots = Path.Combine(target, BackupLayout.SnapshotsFolder);
        Directory.CreateDirectory(snapshots);
        // One backup per data folder (it shares the temp folder) and one per target.
        Directory.CreateDirectory(DataTempFolder());
        await using var dataLock = AcquireLock(DataTempFolder(), paths.DataDirectory);
        await using var targetLock = AcquireLock(target, target);

        var now = TruncateToSeconds(time.GetUtcNow().UtcDateTime);
        var existing = ListSnapshots(snapshots);
        var newest = existing.Count > 0 ? existing.Keys.Max() : DateTime.MinValue;
        if (!force && existing.Count > 0 && now - newest < settings.SkipIfNewerThan)
        {
            LogSkipped(newest);
            return new BackupResult(null, null, 0, []);
        }

        var keyId = publicKey is null ? null : BackupEncryption.KeyId(publicKey);
        await CheckAndWriteMarkerAsync(target, keyId, cancellationToken);
        WarnAboutPrivateKeyFiles(target);
        DeleteLeftovers(snapshots, target);

        while (existing.ContainsKey(now))
        {
            now = now.AddSeconds(1);
        }

        var name = BackupLayout.SnapshotName(now);
        var partial = Path.Combine(snapshots, BackupLayout.PartialPrefix + name);
        Directory.CreateDirectory(partial);

        var database = await WriteDatabaseAsync(partial, publicKey, cancellationToken);
        var keyRing = await WriteKeyRingAsync(partial, publicKey, cancellationToken);
        // Attachments after the database: every attachment a row of the snapshot refers to was
        // stored before that row was committed, so it is in the blob store now.
        var (blobs, newBlobFiles) = await WriteBlobsAsync(target, publicKey, cancellationToken);

        var manifest = new BackupManifest(
            BackupManifest.CurrentFormatVersion,
            now,
            publicKey is not null,
            keyId,
            database.File,
            database.Counts,
            blobs,
            keyRing);
        await File.WriteAllLinesAsync(
            Path.Combine(partial, BackupLayout.ObjectsFile), blobs.Select(b => b.StoredPath), cancellationToken);
        var manifestJson = JsonSerializer.SerializeToUtf8Bytes(manifest, BackupManifest.JsonOptions);
        await WriteFileAsync(
            new MemoryStream(manifestJson),
            Path.Combine(partial, BackupLayout.ManifestFile + Suffix(publicKey)),
            publicKey,
            cancellationToken);

        var final = Path.Combine(snapshots, name);
        Directory.Move(partial, final);
        LogCreated(final, blobs.Count, newBlobFiles);

        var deleted = Rotate(target, settings);
        return new BackupResult(final, manifest, newBlobFiles, deleted);
    }

    /// <summary>Complete snapshots of a target's <c>snapshots</c> folder by time.</summary>
    public static SortedDictionary<DateTime, string> ListSnapshots(string snapshotsFolder)
    {
        var result = new SortedDictionary<DateTime, string>();
        if (!Directory.Exists(snapshotsFolder))
        {
            return result;
        }

        foreach (var directory in Directory.EnumerateDirectories(snapshotsFolder))
        {
            if (BackupLayout.TryParseSnapshotName(Path.GetFileName(directory), out var utc))
            {
                result[utc] = directory;
            }
        }

        return result;
    }

    /// <summary>Row counts of every table of a SQLite file.</summary>
    public static async Task<Dictionary<string, long>> CountRowsAsync(string databaseFile, CancellationToken cancellationToken)
    {
        await using var connection = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = databaseFile,
            Mode = SqliteOpenMode.ReadOnly,
            Pooling = false,
        }.ToString());
        await connection.OpenAsync(cancellationToken);
        var tables = new List<string>();
        await using (var list = connection.CreateCommand())
        {
            list.CommandText = "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name";
            await using var reader = await list.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
            {
                tables.Add(reader.GetString(0));
            }
        }

        var counts = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var table in tables)
        {
            await using var count = connection.CreateCommand();
#pragma warning disable CA2100 // Table names come from sqlite_master and are quoted.
            count.CommandText = $"SELECT COUNT(*) FROM \"{table.Replace("\"", "\"\"", StringComparison.Ordinal)}\"";
#pragma warning restore CA2100
            counts[table] = (long)(await count.ExecuteScalarAsync(cancellationToken))!;
        }

        return counts;
    }

    private void CheckTargetOutsideData(string target)
    {
        // The default target is <data>/backups; anything else inside the data folder (the
        // database or blob folder itself) would back up into the data it reads.
        var data = Path.TrimEndingDirectorySeparator(Path.GetFullPath(paths.DataDirectory));
        var defaultTarget = Path.Combine(data, "backups");
        var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        var trimmed = Path.TrimEndingDirectorySeparator(target);
        var insideData = trimmed.Equals(data, comparison)
            || trimmed.StartsWith(data + Path.DirectorySeparatorChar, comparison);
        if (insideData && !trimmed.Equals(defaultTarget, comparison))
        {
            throw new InvalidOperationException(
                $"The backup target {target} is inside the data folder; use its 'backups' folder or a folder outside it.");
        }
    }

    private static FileStream AcquireLock(string folder, string target)
    {
        try
        {
            return new FileStream(
                Path.Combine(folder, BackupLayout.LockFile),
                FileMode.OpenOrCreate,
                FileAccess.ReadWrite,
                FileShare.None,
                bufferSize: 1,
                FileOptions.DeleteOnClose);
        }
        catch (IOException exception)
        {
            throw new InvalidOperationException($"Another backup of {target} is running.", exception);
        }
    }

    private static async Task CheckAndWriteMarkerAsync(string target, string? keyId, CancellationToken cancellationToken)
    {
        var markerFile = Path.Combine(target, BackupLayout.TargetMarkerFile);
        if (File.Exists(markerFile))
        {
            var marker = JsonSerializer.Deserialize<BackupTargetMarker>(
                await File.ReadAllBytesAsync(markerFile, cancellationToken), BackupManifest.JsonOptions);
            if (marker is { Encrypted: true } && keyId is null)
            {
                throw new InvalidOperationException(
                    $"The backup target {target} holds encrypted backups, but no backup public key is configured " +
                    $"({BackupSettings.SectionName}:PublicKeyFile). Refusing to write a plain backup there.");
            }

            if (marker is not null && marker.Encrypted == (keyId is not null) && marker.KeyId == keyId)
            {
                return;
            }
        }

        var json = JsonSerializer.SerializeToUtf8Bytes(
            new BackupTargetMarker(BackupManifest.CurrentFormatVersion, keyId is not null, keyId),
            BackupManifest.JsonOptions);
        await File.WriteAllBytesAsync(markerFile, json, cancellationToken);
    }

    private void WarnAboutPrivateKeyFiles(string target)
    {
        // The certificate export and the backup private key must never sit next to the backup.
        foreach (var file in Directory.EnumerateFiles(target))
        {
            var fileName = Path.GetFileName(file);
            if (fileName.EndsWith(".pfx", StringComparison.OrdinalIgnoreCase)
                || fileName.EndsWith(".p12", StringComparison.OrdinalIgnoreCase)
                || fileName.Contains("private", StringComparison.OrdinalIgnoreCase))
            {
                LogKeyFileInTarget(file);
            }
        }
    }

    private void DeleteLeftovers(string snapshots, string target)
    {
        foreach (var directory in Directory.EnumerateDirectories(snapshots, BackupLayout.PartialPrefix + "*"))
        {
            Directory.Delete(directory, recursive: true);
        }

        var blobTemp = Path.Combine(target, BackupLayout.BlobsFolder, ".tmp");
        if (Directory.Exists(blobTemp))
        {
            Directory.Delete(blobTemp, recursive: true);
        }

        // Left by an interrupted run; the data folder lock is held, so no other run uses them.
        foreach (var file in Directory.EnumerateFiles(DataTempFolder(), "*.db"))
        {
            File.Delete(file);
        }
    }

    private string DataTempFolder() => Path.Combine(paths.DataDirectory, "backup-tmp");

    private async Task<(BackupFile File, Dictionary<string, long> Counts)> WriteDatabaseAsync(
        string partial, RSA? publicKey, CancellationToken cancellationToken)
    {
        var tempFolder = DataTempFolder();
        Directory.CreateDirectory(tempFolder);
        var copy = Path.Combine(tempFolder, Guid.NewGuid().ToString("N") + ".db");
        try
        {
            await using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder(paths.ConnectionString)
            {
                Pooling = false,
                DefaultTimeout = 60,
            }.ToString()))
            {
                await connection.OpenAsync(cancellationToken);
                await using var vacuum = connection.CreateCommand();
                // One read transaction: a consistent copy while the server keeps writing.
                vacuum.CommandText = "VACUUM INTO $file";
                vacuum.Parameters.AddWithValue("$file", copy);
                await vacuum.ExecuteNonQueryAsync(cancellationToken);
            }

            var counts = await CountRowsAsync(copy, cancellationToken);
            var name = BackupLayout.DatabaseFile + Suffix(publicKey);
            var (sha256, size) = await WriteFileAsync(
                OpenRead(copy), Path.Combine(partial, name), publicKey, cancellationToken);
            return (new BackupFile(name, sha256, size), counts);
        }
        finally
        {
            File.Delete(copy);
        }
    }

    private async Task<List<BackupFile>> WriteKeyRingAsync(string partial, RSA? publicKey, CancellationToken cancellationToken)
    {
        var files = new List<BackupFile>();
        if (!Directory.Exists(paths.KeyRingDirectory))
        {
            return files;
        }

        var keys = Path.Combine(partial, BackupLayout.KeysFolder);
        Directory.CreateDirectory(keys);
        foreach (var file in Directory.EnumerateFiles(paths.KeyRingDirectory, "*.xml").Order(StringComparer.Ordinal))
        {
            var fileName = Path.GetFileName(file);
            var (sha256, size) = await WriteFileAsync(
                OpenRead(file), Path.Combine(keys, fileName + Suffix(publicKey)), publicKey, cancellationToken);
            files.Add(new BackupFile(fileName, sha256, size));
        }

        return files;
    }

    private async Task<(List<BackupBlob> Blobs, int NewFiles)> WriteBlobsAsync(
        string target, RSA? publicKey, CancellationToken cancellationToken)
    {
        var blobs = new List<BackupBlob>();
        var newFiles = 0;
        if (!Directory.Exists(paths.BlobDirectory))
        {
            return (blobs, newFiles);
        }

        var spki = publicKey?.ExportSubjectPublicKeyInfo();
        var blobTarget = Path.Combine(target, BackupLayout.BlobsFolder);
        foreach (var file in Directory.EnumerateFiles(paths.BlobDirectory, "*", SearchOption.AllDirectories).Order(StringComparer.Ordinal))
        {
            var sha256 = Path.GetFileName(file);
            var folder = Path.GetFileName(Path.GetDirectoryName(file))!;
            if (sha256.Length != 64 || !sha256.All(char.IsAsciiHexDigit) || !sha256.StartsWith(folder, StringComparison.OrdinalIgnoreCase))
            {
                continue; // .tmp and anything else that is not a stored blob
            }

            sha256 = sha256.ToLowerInvariant();
            var storedPath = StoredPath(sha256, spki);
            var destination = Path.Combine(blobTarget, storedPath);
            if (File.Exists(destination))
            {
                blobs.Add(new BackupBlob(sha256, new FileInfo(file).Length, storedPath));
                continue;
            }

            Stream source;
            try
            {
                source = OpenRead(file);
            }
            catch (FileNotFoundException)
            {
                continue; // deleted since the listing; the database snapshot no longer refers to it
            }

            var temp = Path.Combine(blobTarget, ".tmp", Guid.NewGuid().ToString("N"));
            var (actual, size) = await WriteFileAsync(source, temp, publicKey, cancellationToken);
            if (actual != sha256)
            {
                File.Delete(temp);
                LogCorruptBlob(file, actual);
                continue;
            }

            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.Move(temp, destination, overwrite: true);
            blobs.Add(new BackupBlob(sha256, size, storedPath));
            newFiles++;
        }

        return (blobs, newFiles);
    }

    /// <summary>
    /// Where an attachment is stored in the target. Encrypted: named by SHA-256 of the public key
    /// and the attachment hash, so the folder does not show which known files it holds.
    /// </summary>
    private static string StoredPath(string sha256, byte[]? spki)
    {
        if (spki is null)
        {
            return $"{sha256[..2]}/{sha256}";
        }

        var name = Convert.ToHexStringLower(SHA256.HashData([.. spki, .. Encoding.ASCII.GetBytes(sha256)]));
        return $"{name[..2]}/{name}{BackupLayout.EncryptedSuffix}";
    }

    /// <summary>Copies (or encrypts) a stream to a new file; returns SHA-256 and size of the plaintext.</summary>
    private static async Task<(string Sha256, long Size)> WriteFileAsync(
        Stream source, string destination, RSA? publicKey, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        await using var hashing = new HashingStream(source);
        await using (var output = new FileStream(
            destination, FileMode.CreateNew, FileAccess.Write, FileShare.None, BufferSize, useAsync: true))
        {
            if (publicKey is null)
            {
                await hashing.CopyToAsync(output, BufferSize, cancellationToken);
            }
            else
            {
                await BackupEncryption.EncryptAsync(hashing, output, publicKey, cancellationToken);
            }

            await output.FlushAsync(cancellationToken);
        }

        return (hashing.FinishHash(), hashing.BytesRead);
    }

    private static FileStream OpenRead(string file) => new(
        file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete, BufferSize, useAsync: true);

    private static string Suffix(RSA? publicKey) => publicKey is null ? string.Empty : BackupLayout.EncryptedSuffix;

    private static DateTime TruncateToSeconds(DateTime utc) =>
        new(utc.Ticks - (utc.Ticks % TimeSpan.TicksPerSecond), DateTimeKind.Utc);

    /// <summary>Deletes snapshots outside the rotation and attachment copies no kept snapshot references.</summary>
    private List<string> Rotate(string target, BackupSettings settings)
    {
        var snapshots = ListSnapshots(Path.Combine(target, BackupLayout.SnapshotsFolder));
        var keep = BackupRotation.SelectToKeep(snapshots.Keys, settings.KeepDaily, settings.KeepWeekly, settings.KeepMonthly);
        var deleted = new List<string>();
        foreach (var (utc, directory) in snapshots)
        {
            if (!keep.Contains(utc))
            {
                Directory.Delete(directory, recursive: true);
                deleted.Add(Path.GetFileName(directory));
            }
        }

        if (deleted.Count > 0)
        {
            LogRotated(deleted.Count);
        }

        var referenced = new HashSet<string>(StringComparer.Ordinal);
        foreach (var (utc, directory) in snapshots)
        {
            if (!keep.Contains(utc))
            {
                continue;
            }

            var objects = Path.Combine(directory, BackupLayout.ObjectsFile);
            if (!File.Exists(objects))
            {
                LogNoObjectList(directory);
                return deleted;
            }

            referenced.UnionWith(File.ReadLines(objects).Where(line => line.Length > 0));
        }

        var blobs = Path.Combine(target, BackupLayout.BlobsFolder);
        if (Directory.Exists(blobs))
        {
            foreach (var file in Directory.EnumerateFiles(blobs, "*", SearchOption.AllDirectories).ToList())
            {
                var relative = Path.GetRelativePath(blobs, file).Replace('\\', '/');
                if (!referenced.Contains(relative))
                {
                    File.Delete(file);
                }
            }
        }

        return deleted;
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Backup skipped: the newest snapshot is from {SnapshotUtc:u}")]
    private partial void LogSkipped(DateTime snapshotUtc);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backup snapshot {Snapshot} written ({Blobs} attachments, {NewBlobs} new)")]
    private partial void LogCreated(string snapshot, int blobs, int newBlobs);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backup rotation deleted {Count} snapshots")]
    private partial void LogRotated(int count);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Backup: the attachment {File} does not match its name (SHA-256 {Actual}); not backed up")]
    private partial void LogCorruptBlob(string file, string actual);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Backup: the snapshot {Snapshot} has no object list; attachment cleanup skipped")]
    private partial void LogNoObjectList(string snapshot);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Backup: {File} looks like a private key or certificate export. Keep keys and the PFX export outside the backup folder")]
    private partial void LogKeyFileInTarget(string file);
}
