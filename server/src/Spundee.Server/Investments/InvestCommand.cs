using System.ServiceProcess;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Configuration;
using Spundee.Server.Data;

namespace Spundee.Server.Investments;

/// <summary>
/// <c>Spundee.Server invest migrate | full-sync</c>: local commands on the imported Trading 212
/// data (server/README.md, Trading 212). Both refuse to run while the Windows service does, because
/// a sync in progress would overwrite the sync state they write.
/// </summary>
internal static class InvestCommand
{
    public const string CommandName = "invest";

    private const string Usage = """
        Usage:
          Spundee.Server invest migrate --from <trading212.db> [--data <data folder>] [--replace]
              Copies the store of the invest CLI into the server database and checks the copy.
              --replace deletes what the server imported so far.
          Spundee.Server invest full-sync [--data <data folder>]
              Makes the next sync read the whole history again, for example after a mapping fix.

        Stop the service first. See server/README.md, Trading 212.
        """;

    public static bool Handles(string[] args) =>
        args.Length > 0 && string.Equals(args[0], CommandName, StringComparison.OrdinalIgnoreCase);

    public static Task<int> RunAsync(string[] args, TextWriter output, TextWriter error, CancellationToken cancellationToken) =>
        RunAsync(args, output, error, IsServiceRunning, cancellationToken);

    internal static async Task<int> RunAsync(
        string[] args, TextWriter output, TextWriter error, Func<bool> isServiceRunning, CancellationToken cancellationToken)
    {
        if (!TryParse(args, out var from, out var data, out var replace))
        {
            await error.WriteLineAsync(Usage);
            return 2;
        }

        try
        {
            if (isServiceRunning())
            {
                throw new InvalidOperationException($"The service {ServerSetup.ServiceName} is running. Stop it first.");
            }

            var paths = new ServerPaths(Path.GetFullPath(data ?? ServerPaths.DefaultDataDirectory()));
            if (!File.Exists(paths.DatabaseFile))
            {
                throw new InvalidOperationException($"There is no server database at {paths.DatabaseFile}. Start the server once first.");
            }

            await using var db = new SpundeeDbContext(
                new DbContextOptionsBuilder<SpundeeDbContext>().UseSqlite(CliStoreMigration.ConnectionString(paths)).Options);
            if ((await db.Database.GetPendingMigrationsAsync(cancellationToken)).Any())
            {
                throw new InvalidOperationException("The server database is from an older version. Start the updated server once first.");
            }

            await (from is null
                ? RequestFullSyncAsync(db, output, cancellationToken)
                : MigrateAsync(db, Path.GetFullPath(from), replace, output, cancellationToken));
            return 0;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or InvalidOperationException or ArgumentException or SqliteException or FormatException or OverflowException)
        {
            await error.WriteLineAsync($"Invest command failed: {exception.Message}");
            return 1;
        }
    }

    private static async Task MigrateAsync(
        SpundeeDbContext db, string from, bool replace, TextWriter output, CancellationToken cancellationToken)
    {
        await db.Database.OpenConnectionAsync(cancellationToken);
        var tables = await CliStoreMigration.RunAsync(
            (SqliteConnection)db.Database.GetDbConnection(), from, replace, cancellationToken);

        // Counts only, never amounts: the output may end up in a chat or an issue.
        foreach (var (table, rows) in tables)
        {
            await output.WriteLineAsync($"  {table}: {rows} rows");
        }

        await output.WriteLineAsync("Copied; row counts, contents and totals equal the CLI store.");
    }

    /// <summary>Sets the mark of an unfinished sync, which makes the next sync of each kind read every page.</summary>
    private static async Task RequestFullSyncAsync(SpundeeDbContext db, TextWriter output, CancellationToken cancellationToken)
    {
        // A kind without a state was never synced, so its first sync reads every page anyway.
        var now = Trading212Values.UtcText(TimeProvider.System.GetUtcNow());
        await db.Set<SyncState>()
            .Where(state => state.SyncStartedAtUtc == null)
            .ExecuteUpdateAsync(state => state.SetProperty(s => s.SyncStartedAtUtc, now), cancellationToken);
        await output.WriteLineAsync("The next sync reads the whole history. Start the service; it syncs two minutes later.");
    }

    private static bool IsServiceRunning()
    {
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        using var service = new ServiceController(ServerSetup.ServiceName);
        try
        {
            return service.Status != ServiceControllerStatus.Stopped;
        }
        catch (InvalidOperationException)
        {
            return false; // Not installed.
        }
    }

    /// <summary>Parses the arguments; <paramref name="from"/> is null for <c>full-sync</c>.</summary>
    private static bool TryParse(string[] args, out string? from, out string? data, out bool replace)
    {
        (from, data, replace) = (null, null, false);
        if (args.Length < 2 || args[1] is not ("migrate" or "full-sync"))
        {
            return false;
        }

        var migrate = args[1] == "migrate";
        for (var i = 2; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--replace" when migrate:
                    replace = true;
                    break;
                case "--from" when migrate && i + 1 < args.Length:
                    from = args[++i];
                    break;
                case "--data" when i + 1 < args.Length:
                    data = args[++i];
                    break;
                default:
                    return false;
            }
        }

        return !migrate || !string.IsNullOrEmpty(from);
    }
}
