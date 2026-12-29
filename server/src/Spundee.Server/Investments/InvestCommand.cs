using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Configuration;
using Spundee.Server.Data;

namespace Spundee.Server.Investments;

/// <summary><c>Spundee.Server invest migrate</c>: the one-time copy of the CLI store (server/README.md, Trading 212).</summary>
internal static class InvestCommand
{
    public const string CommandName = "invest";

    private const string Usage = """
        Usage:
          Spundee.Server invest migrate --from <trading212.db> [--data <data folder>] [--replace]
              Copies the store of the invest CLI into the server database and checks the copy.
              Stop the service first. --replace deletes what the server imported so far.

        See server/README.md, Trading 212.
        """;

    public static bool Handles(string[] args) =>
        args.Length > 0 && string.Equals(args[0], CommandName, StringComparison.OrdinalIgnoreCase);

    public static async Task<int> RunAsync(string[] args, TextWriter output, TextWriter error, CancellationToken cancellationToken)
    {
        if (!TryParse(args, out var from, out var data, out var replace))
        {
            await error.WriteLineAsync(Usage);
            return 2;
        }

        try
        {
            var paths = new ServerPaths(Path.GetFullPath(data ?? ServerPaths.DefaultDataDirectory()));
            if (!File.Exists(paths.DatabaseFile))
            {
                throw new InvalidOperationException($"There is no server database at {paths.DatabaseFile}. Start the server once first.");
            }

            await using var db = new SpundeeDbContext(
                new DbContextOptionsBuilder<SpundeeDbContext>().UseSqlite(paths.ConnectionString).Options);
            if ((await db.Database.GetPendingMigrationsAsync(cancellationToken)).Any())
            {
                throw new InvalidOperationException("The server database is from an older version. Start the updated server once first.");
            }

            await db.Database.OpenConnectionAsync(cancellationToken);
            var tables = await CliStoreMigration.RunAsync(
                (SqliteConnection)db.Database.GetDbConnection(), Path.GetFullPath(from), replace, cancellationToken);

            // Counts only, never amounts: the output may end up in a chat or an issue.
            foreach (var (table, rows) in tables)
            {
                await output.WriteLineAsync($"  {table}: {rows} rows");
            }

            await output.WriteLineAsync("Copied; row counts, contents and totals equal the CLI store.");
            return 0;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or InvalidOperationException or ArgumentException or SqliteException or FormatException or OverflowException)
        {
            await error.WriteLineAsync($"Invest command failed: {exception.Message}");
            return 1;
        }
    }

    private static bool TryParse(string[] args, out string from, out string? data, out bool replace)
    {
        (from, data, replace) = (string.Empty, null, false);
        if (args.Length < 2 || args[1] != "migrate")
        {
            return false;
        }

        for (var i = 2; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--replace":
                    replace = true;
                    break;
                case "--from" when i + 1 < args.Length:
                    from = args[++i];
                    break;
                case "--data" when i + 1 < args.Length:
                    data = args[++i];
                    break;
                default:
                    return false;
            }
        }

        return from.Length > 0;
    }
}
