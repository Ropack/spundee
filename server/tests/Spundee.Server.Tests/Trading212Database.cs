using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Configuration;
using Spundee.Server.Data;
using Spundee.Server.Investments;

namespace Spundee.Server.Tests;

/// <summary>A migrated server database in a temporary data folder, with CLI stores next to it.</summary>
public sealed class Trading212Database : IAsyncDisposable
{
    /// <summary>The clock of the CLI stores in the fixtures.</summary>
    internal static readonly DateTimeOffset FixtureTime = new(2030, 6, 1, 0, 0, 0, TimeSpan.Zero);

    /// <summary>Server table and CLI table.</summary>
    private static readonly (string Server, string Cli)[] Tables =
    [
        ("invest_raw_items", "raw_items"),
        ("invest_trades", "trades"),
        ("invest_trade_charges", "trade_charges"),
        ("invest_dividends", "dividends"),
        ("invest_cash_transactions", "cash_transactions"),
        ("invest_sync_state", "sync_state"),
    ];

    private Trading212Database()
    {
    }

    internal ServerPaths Paths { get; } = new(SpundeeServerFactory.NewDataDirectory());

    public static async Task<Trading212Database> CreateAsync()
    {
        var database = new Trading212Database();
        Directory.CreateDirectory(database.Paths.DataDirectory);
        await using var db = database.Open();
        await db.Database.MigrateAsync(TestContext.Current.CancellationToken);
        return database;
    }

    internal SpundeeDbContext Open() =>
        new(new DbContextOptionsBuilder<SpundeeDbContext>().UseSqlite(Paths.ConnectionString).Options);

    /// <summary>Syncs like the job: a new context for each kind.</summary>
    internal async Task<Dictionary<HistoryKind, SyncCounts>> SyncAsync(FakeTrading212 api, params HistoryKind[] kinds)
    {
        var client = api.Client();
        var counts = new Dictionary<HistoryKind, SyncCounts>();
        foreach (var kind in kinds.Length == 0 ? Enum.GetValues<HistoryKind>() : kinds)
        {
            await using var db = Open();
            counts[kind] = await new Trading212Importer(db, new FixedTime(FixtureTime))
                .SyncAsync(client, kind, TestContext.Current.CancellationToken);
        }

        return counts;
    }

    /// <summary>Writes the CLI store of a fixture dump and returns its path.</summary>
    internal async Task<string> CreateCliStoreAsync(string fixture)
    {
        var path = Path.Combine(Paths.DataDirectory, Path.ChangeExtension(fixture, ".db"));
        await ExecuteAsync(path, await File.ReadAllTextAsync(FakeTrading212.FixturePath(fixture)));
        return path;
    }

    internal static async Task ExecuteAsync(string databaseFile, string sql)
    {
        await using var connection = new SqliteConnection($"Data Source={databaseFile};Pooling=False");
        await connection.OpenAsync(TestContext.Current.CancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        await command.ExecuteNonQueryAsync(TestContext.Current.CancellationToken);
    }

    /// <summary>Asserts that every cell of the server tables equals the CLI store.</summary>
    /// <param name="cliStore">Path of the CLI store.</param>
    /// <param name="compareJson">False when the API items were stored by each side in its own JSON formatting.</param>
    internal async Task AssertEqualsAsync(string cliStore, bool compareJson)
    {
        foreach (var (server, cli) in Tables)
        {
            var expected = await RowsAsync(cliStore, cli, compareJson);
            Assert.NotEmpty(expected);
            Assert.Equal(expected, await RowsAsync(Paths.DatabaseFile, server, compareJson));
        }
    }

    public ValueTask DisposeAsync()
    {
        SqliteConnection.ClearAllPools();
        Directory.Delete(Paths.DataDirectory, recursive: true);
        return ValueTask.CompletedTask;
    }

    // Rows as sorted "column=value" texts, with the column names of both sides brought together
    // independently of the mapping in CliStoreMigration.
    private static async Task<List<string>> RowsAsync(string databaseFile, string table, bool compareJson)
    {
        await using var connection = new SqliteConnection($"Data Source={databaseFile};Pooling=False");
        await connection.OpenAsync(TestContext.Current.CancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = $"SELECT * FROM {table}";
        await using var reader = await command.ExecuteReaderAsync(TestContext.Current.CancellationToken);
        var rows = new List<string>();
        while (await reader.ReadAsync(TestContext.Current.CancellationToken))
        {
            rows.Add(string.Join('\n', Enumerable.Range(0, reader.FieldCount)
                .Select(i => (Name: Normalise(reader.GetName(i)), Value: reader.IsDBNull(i) ? "NULL" : reader.GetValue(i)))
                .Where(cell => compareJson || cell.Name != "json")
                .Select(cell => $"{cell.Name}={cell.Value}")
                .Order(StringComparer.Ordinal)));
        }

        rows.Sort(StringComparer.Ordinal);
        return rows;
    }

    private static string Normalise(string column) => column == "time"
        ? "occurredat"
        : column.Replace("_utc", "", StringComparison.Ordinal).Replace("_", "", StringComparison.Ordinal).ToLowerInvariant();
}
