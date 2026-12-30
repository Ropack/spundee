using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Logging.Abstractions;
using Spundee.Server.Configuration;
using Spundee.Server.Secrets;

namespace Spundee.Server.Backups;

/// <summary>
/// <c>Spundee.Server backup run | restore | keygen</c> (ADR-0024, server/README.md, Backups).
/// </summary>
internal static class BackupCommand
{
    public const string CommandName = "backup";

    public const string PublicKeyFileName = "spundee-backup-public.pem";
    public const string PrivateKeyFileName = "spundee-backup-private.pem";

    public static bool Handles(string[] args) =>
        args.Length > 0 && string.Equals(args[0], CommandName, StringComparison.OrdinalIgnoreCase);

    public static Task<int> RunAsync(string[] args, TextWriter output, TextWriter error, CancellationToken cancellationToken) =>
        RunAsync(args, output, error, new SystemConsoleKeys(), Console.IsInputRedirected, BuildConfiguration(), cancellationToken);

    internal static async Task<int> RunAsync(
        string[] args,
        TextWriter output,
        TextWriter error,
        IConsoleKeys keys,
        bool inputRedirected,
        IConfiguration configuration,
        CancellationToken cancellationToken)
    {
        if (args.Length < 2 || !TryParseOptions(args.AsSpan(2), out var positional, out var options))
        {
            await error.WriteLineAsync(Usage);
            return 2;
        }

        try
        {
            switch (args[1])
            {
                case "run" when positional.Count == 0:
                    return await RunBackupAsync(options, output, configuration, cancellationToken);
                case "restore" when positional.Count == 1 && options.ContainsKey("--data"):
                    return await RestoreAsync(positional[0], options, output, error, keys, inputRedirected, cancellationToken);
                case "keygen" when positional.Count == 0 && options.ContainsKey("--out"):
                    return await KeygenAsync(options["--out"], output, error, keys, inputRedirected, cancellationToken);
                default:
                    await error.WriteLineAsync(Usage);
                    return 2;
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or InvalidOperationException or InvalidDataException or CryptographicException or ArgumentException)
        {
            await error.WriteLineAsync($"Backup command failed: {exception.Message}");
            return 1;
        }
    }

    private static async Task<int> RunBackupAsync(
        Dictionary<string, string> options, TextWriter output, IConfiguration configuration, CancellationToken cancellationToken)
    {
        var contentRoot = AppContext.BaseDirectory;
        var settings = BackupSettings.Bind(configuration);
        var paths = options.TryGetValue("--data", out var data)
            ? new ServerPaths(Path.GetFullPath(data))
            : ServerPaths.Resolve(configuration, new CommandEnvironment(contentRoot));
        var target = options.TryGetValue("--target", out var targetOption)
            ? Path.GetFullPath(targetOption)
            : settings.ResolveTarget(paths, contentRoot);
        var keyFile = options.TryGetValue("--public-key", out var keyOption)
            ? Path.GetFullPath(keyOption)
            : settings.ResolvePublicKeyFile(contentRoot);

        using var publicKey = keyFile is null ? null : BackupEncryption.LoadPublicKey(keyFile);
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        var result = await writer.CreateAsync(target, publicKey, settings, force: true, cancellationToken);
        await output.WriteLineAsync(
            $"Snapshot {result.SnapshotDirectory} written{(publicKey is null ? string.Empty : " (encrypted)")}: " +
            $"{result.Manifest!.Blobs.Count} attachments ({result.NewBlobFiles} new), " +
            $"{result.Manifest.KeyRingFiles.Count} key ring files; rotation deleted {result.DeletedSnapshots.Count} snapshots.");
        return 0;
    }

    private static async Task<int> RestoreAsync(
        string from,
        Dictionary<string, string> options,
        TextWriter output,
        TextWriter error,
        IConsoleKeys keys,
        bool inputRedirected,
        CancellationToken cancellationToken)
    {
        var snapshot = BackupRestorer.ResolveSnapshot(from);
        RSA? privateKey = null;
        try
        {
            if (BackupRestorer.IsEncrypted(snapshot) && !options.ContainsKey("--private-key"))
            {
                await error.WriteLineAsync("The snapshot is encrypted: give --private-key <file>.");
                return 2;
            }

            if (options.TryGetValue("--private-key", out var keyFile))
            {
                char[] password = [];
                try
                {
                    if (BackupEncryption.IsPasswordProtected(keyFile))
                    {
                        var read = await PromptAsync("Password of the backup private key (hidden): ", output, error, keys, inputRedirected, cancellationToken);
                        if (read is null)
                        {
                            return 1;
                        }

                        password = read;
                    }

                    privateKey = BackupEncryption.LoadPrivateKey(keyFile, password);
                }
                finally
                {
                    Array.Clear(password);
                }
            }

            await output.WriteLineAsync($"Restoring {snapshot} ...");
            var result = await BackupRestorer.RestoreAsync(snapshot, options["--data"], privateKey, cancellationToken);
            foreach (var (table, count) in result.TableRowCounts.OrderBy(t => t.Key, StringComparer.Ordinal))
            {
                await output.WriteLineAsync($"  {table}: {count} rows");
            }

            await output.WriteLineAsync(
                $"Restored into {Path.GetFullPath(options["--data"])}: database (SHA-256 and integrity checked), " +
                $"{result.Blobs} attachments (hashes checked), {result.KeyRingFiles} key ring files.");
            await output.WriteLineAsync(
                $"Revoked {result.RevokedTokens} OAuth tokens and {result.RevokedAuthorizations} authorizations: every client must sign in again.");
            return 0;
        }
        finally
        {
            privateKey?.Dispose();
        }
    }

    private static async Task<int> KeygenAsync(
        string outFolder, TextWriter output, TextWriter error, IConsoleKeys keys, bool inputRedirected, CancellationToken cancellationToken)
    {
        var folder = Path.GetFullPath(outFolder);
        var publicFile = Path.Combine(folder, PublicKeyFileName);
        var privateFile = Path.Combine(folder, PrivateKeyFileName);
        if (File.Exists(publicFile) || File.Exists(privateFile))
        {
            await error.WriteLineAsync($"{folder} already holds a backup key; nothing was written.");
            return 1;
        }

        var password = await PromptAsync("New password for the backup private key (hidden): ", output, error, keys, inputRedirected, cancellationToken);
        if (password is null)
        {
            return 1;
        }

        var again = await PromptAsync("The same password again: ", output, error, keys, inputRedirected, cancellationToken);
        try
        {
            if (again is null)
            {
                return 1;
            }

            if (!password.AsSpan().SequenceEqual(again))
            {
                await error.WriteLineAsync("The passwords differ; nothing was written.");
                return 1;
            }

            if (password.Length < 12)
            {
                await error.WriteLineAsync("Use a password of at least 12 characters; nothing was written.");
                return 1;
            }

            var (publicPem, privatePem) = BackupEncryption.CreateKeyPair(password);
            Directory.CreateDirectory(folder);
            await File.WriteAllTextAsync(privateFile, privatePem, cancellationToken);
            await File.WriteAllTextAsync(publicFile, publicPem, cancellationToken);
            using var key = RSA.Create();
            key.ImportFromPem(publicPem);
            await output.WriteLineAsync($"Wrote {publicFile} (for the server) and {privateFile} (keep it, with its password, outside the backup folder).");
            await output.WriteLineAsync($"Key id: {BackupEncryption.KeyId(key)}");
            return 0;
        }
        finally
        {
            Array.Clear(password);
            if (again is not null)
            {
                Array.Clear(again);
            }
        }
    }

    private static async Task<char[]?> PromptAsync(
        string prompt, TextWriter output, TextWriter error, IConsoleKeys keys, bool inputRedirected, CancellationToken cancellationToken)
    {
        if (inputRedirected)
        {
            await error.WriteLineAsync("Refusing redirected input: type the password at the hidden prompt of an interactive console.");
            return null;
        }

        await output.WriteAsync(prompt);
        await output.FlushAsync(cancellationToken);
        var bytes = HiddenInput.Read(keys, multiline: false, out var inputError);
        await output.WriteLineAsync();
        if (bytes is null)
        {
            await error.WriteLineAsync(inputError);
            return null;
        }

        try
        {
            return Encoding.UTF8.GetChars(bytes);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private static bool TryParseOptions(
        ReadOnlySpan<string> args, out List<string> positional, out Dictionary<string, string> options)
    {
        positional = [];
        options = new Dictionary<string, string>(StringComparer.Ordinal);
        for (var i = 0; i < args.Length; i++)
        {
            if (args[i] is "--data" or "--target" or "--public-key" or "--private-key" or "--out")
            {
                if (i + 1 >= args.Length || !options.TryAdd(args[i], args[i + 1]))
                {
                    return false;
                }

                i++;
            }
            else if (args[i].StartsWith("--", StringComparison.Ordinal))
            {
                return false;
            }
            else
            {
                positional.Add(args[i]);
            }
        }

        return true;
    }

    // The settings the server reads, minus the service's registry environment: appsettings.json
    // next to the binary and this process's environment variables.
    private static IConfigurationRoot BuildConfiguration() => new ConfigurationBuilder()
        .SetBasePath(AppContext.BaseDirectory)
        .AddJsonFile("appsettings.json", optional: true)
        .AddEnvironmentVariables()
        .Build();

    private sealed class CommandEnvironment(string contentRoot) : IHostEnvironment
    {
        public string EnvironmentName { get; set; } = Environments.Production;

        public string ApplicationName { get; set; } = "Spundee.Server";

        public string ContentRootPath { get; set; } = contentRoot;

        public Microsoft.Extensions.FileProviders.IFileProvider ContentRootFileProvider { get; set; } =
            new Microsoft.Extensions.FileProviders.NullFileProvider();
    }

    private const string Usage = """
        Usage:
          Spundee.Server backup run [--data <data folder>] [--target <backup folder>] [--public-key <file>]
              Writes a snapshot now (elevated console on the PC: the data folder is locked down).
          Spundee.Server backup restore <snapshot or backup folder> --data <empty data folder> [--private-key <file>]
              Restores a snapshot (the newest one of a backup folder), checks it and
              revokes every sign-in in it: every client must sign in again.
          Spundee.Server backup keygen --out <folder>
              Creates the backup key pair; asks for the private key's password (hidden).

        See server/README.md, Backups.
        """;
}
