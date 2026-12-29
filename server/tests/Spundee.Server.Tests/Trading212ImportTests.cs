using System.Net;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Investments;

namespace Spundee.Server.Tests;

/// <summary>
/// The import rules of ADR-0020 on the server, the same rows as the CLI for the same history
/// (<c>packages/spundee_invest/test/server_parity_test.dart</c>), and the copy of the CLI store.
/// </summary>
public sealed class Trading212ImportTests : IAsyncLifetime
{
    private Trading212Database database = null!;

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    public async ValueTask InitializeAsync() => database = await Trading212Database.CreateAsync();

    public ValueTask DisposeAsync() => database.DisposeAsync();

    [Fact]
    public async Task Sync_stores_the_same_rows_as_the_cli()
    {
        var counts = await database.SyncAsync(FakeTrading212.FromFixture());

        await database.AssertEqualsAsync(await database.CreateCliStoreAsync("api.sql"), compareJson: false);
        Assert.Equal(1, counts[HistoryKind.Trade].NotFilled);
        Assert.Equal(2, counts[HistoryKind.Transaction].Unmapped);
        Assert.DoesNotContain(counts[HistoryKind.Transaction].Problems, p => p.Contains("not a number", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Migrated_store_equals_the_cli_store_and_the_next_sync_continues_from_it()
    {
        var cliStore = await database.CreateCliStoreAsync("csv_then_api.sql");

        Assert.Equal(0, (await MigrateAsync(cliStore)).ExitCode);
        await database.AssertEqualsAsync(cliStore, compareJson: true);

        var counts = await database.SyncAsync(FakeTrading212.FromFixture());
        Assert.All(counts.Values, c =>
        {
            Assert.False(c.Full);
            Assert.Equal((0, 0, 0), (c.Added, c.Matched, c.Updated));
        });
        await database.AssertEqualsAsync(cliStore, compareJson: false);
    }

    [Fact]
    public async Task Sync_completes_migrated_csv_rows_like_the_cli()
    {
        var csvStore = await database.CreateCliStoreAsync("csv.sql");
        Assert.Equal(0, (await MigrateAsync(csvStore)).ExitCode);

        var counts = await database.SyncAsync(FakeTrading212.FromFixture());

        Assert.Equal(2, counts[HistoryKind.Trade].Matched);
        Assert.Equal(1, counts[HistoryKind.Dividend].Matched);
        Assert.Equal(2, counts[HistoryKind.Transaction].Matched);
        await database.AssertEqualsAsync(await database.CreateCliStoreAsync("csv_then_api.sql"), compareJson: false);
    }

    [Fact]
    public async Task Migration_refuses_to_mix_with_server_data_unless_told_to_replace_it()
    {
        var cliStore = await database.CreateCliStoreAsync("api.sql");
        var api = new FakeTrading212();
        api.Items[FakeTrading212.Transactions].Add(FakeTrading212.Transaction("SERVER-ONLY"));
        await database.SyncAsync(api, HistoryKind.Transaction);

        var refused = await MigrateAsync(cliStore);
        Assert.Equal(1, refused.ExitCode);
        Assert.Contains("--replace", refused.Error, StringComparison.Ordinal);
        await using (var db = database.Open())
        {
            Assert.Equal("SERVER-ONLY", (await db.Set<CashTransaction>().SingleAsync(Ct)).ApiKey);
        }

        var replaced = await MigrateAsync(cliStore, "--replace");
        Assert.Equal(0, replaced.ExitCode);
        Assert.Contains("invest_trades: 7 rows", replaced.Output, StringComparison.Ordinal);
        await database.AssertEqualsAsync(cliStore, compareJson: true);
    }

    [Fact]
    public async Task Migration_keeps_the_mark_of_an_unfinished_cli_sync()
    {
        var cliStore = await database.CreateCliStoreAsync("api.sql");
        await Trading212Database.ExecuteAsync(cliStore, "UPDATE sync_state SET syncStartedAt = '2030-06-01T00:00:00.000Z'");
        Assert.Equal(0, (await MigrateAsync(cliStore)).ExitCode);

        var counts = await database.SyncAsync(FakeTrading212.FromFixture());

        Assert.All(counts.Values, c => Assert.True(c.Full));
    }

    [Fact]
    public async Task Migration_rejects_a_missing_file_another_schema_version_and_bad_arguments()
    {
        var missing = Path.Combine(database.Paths.DataDirectory, "missing.db");
        Assert.Equal(1, (await MigrateAsync(missing)).ExitCode);
        Assert.False(File.Exists(missing));

        var cliStore = await database.CreateCliStoreAsync("api.sql");
        await Trading212Database.ExecuteAsync(cliStore, "PRAGMA user_version = 3");
        var newer = await MigrateAsync(cliStore);
        Assert.Equal(1, newer.ExitCode);
        Assert.Contains("schema version 3", newer.Error, StringComparison.Ordinal);

        Assert.Equal(2, await InvestCommand.RunAsync(["invest", "migrate"], TextWriter.Null, TextWriter.Null, Ct));
        Assert.Equal(2, await InvestCommand.RunAsync(["invest", "key"], TextWriter.Null, TextWriter.Null, Ct));
    }

    [Fact]
    public async Task Incremental_sync_stops_at_the_first_known_page_and_picks_up_new_items()
    {
        var api = WithTransactions(120);
        Assert.Equal(3, (await SyncTransactionsAsync(api)).Pages);

        api.Items[FakeTrading212.Transactions].Insert(0, FakeTrading212.Transaction("NEW"));
        var second = await SyncTransactionsAsync(api);
        Assert.Equal((false, 2, 1), (second.Full, second.Pages, second.Added));

        var third = await SyncTransactionsAsync(api);
        Assert.Equal((false, 1, 0), (third.Full, third.Pages, third.Added));
    }

    [Fact]
    public async Task An_interrupted_sync_leaves_no_gap()
    {
        var api = WithTransactions(120);
        await SyncTransactionsAsync(api);
        // More than one page of new items; the first page is stored, the second fails.
        api.Items[FakeTrading212.Transactions].InsertRange(
            0, Enumerable.Range(0, 70).Select(i => FakeTrading212.Transaction($"NEW{i}")));
        api.Intercept = r => r.RequestUri!.Query.Contains("cursor=50", StringComparison.Ordinal)
            ? FakeTrading212.Response(HttpStatusCode.NotFound)
            : null;
        await Assert.ThrowsAsync<Trading212Exception>(() => SyncTransactionsAsync(api));
        Assert.Equal(170, await CountTransactionsAsync());

        // The first page is fully known now, but the next sync must not stop there.
        api.Intercept = null;
        var next = await SyncTransactionsAsync(api);
        Assert.Equal((true, 4, 20), (next.Full, next.Pages, next.Added));
        Assert.Equal(190, await CountTransactionsAsync());

        var after = await SyncTransactionsAsync(api);
        Assert.Equal((false, 1), (after.Full, after.Pages));
    }

    [Fact]
    public async Task A_changed_item_updates_its_row_and_charges()
    {
        var api = FakeTrading212.FromFixture();
        await database.SyncAsync(api);
        var orders = api.Items[FakeTrading212.Orders];
        orders[^1] = orders[^1].Replace("-0.28", "-0.31", StringComparison.Ordinal);

        var counts = await database.SyncAsync(api, HistoryKind.Trade);

        Assert.Equal((1, 6), (counts[HistoryKind.Trade].Updated, counts[HistoryKind.Trade].Unchanged));
        await using var db = database.Open();
        Assert.Equal("-0.31", (await db.Set<TradeCharge>().SingleAsync(c => c.TradeId == "api:1", Ct)).Amount);
    }

    [Fact]
    public async Task Owner_supplied_splits_are_left_alone_by_sync_and_migration()
    {
        await using (var db = database.Open())
        {
            db.Add(new ManualSplit
            {
                Id = Guid.NewGuid(),
                Isin = "XS0000000001",
                Day = "2030-06-10",
                NewShares = "10",
                OldShares = "1",
                CreatedAtUtc = "2030-06-11T00:00:00.000Z",
            });
            await db.SaveChangesAsync(Ct);
        }

        await database.SyncAsync(FakeTrading212.FromFixture());
        Assert.Equal(0, (await MigrateAsync(await database.CreateCliStoreAsync("api.sql"), "--replace")).ExitCode);

        await using var after = database.Open();
        Assert.Equal("10", (await after.Set<ManualSplit>().SingleAsync(Ct)).NewShares);
    }

    private static FakeTrading212 WithTransactions(int count)
    {
        var api = new FakeTrading212();
        api.Items[FakeTrading212.Transactions].AddRange(Enumerable.Range(0, count).Select(i => FakeTrading212.Transaction($"T{i}")));
        return api;
    }

    private async Task<SyncCounts> SyncTransactionsAsync(FakeTrading212 api) =>
        (await database.SyncAsync(api, HistoryKind.Transaction))[HistoryKind.Transaction];

    private async Task<int> CountTransactionsAsync()
    {
        await using var db = database.Open();
        return await db.Set<CashTransaction>().CountAsync(Ct);
    }

    private async Task<(int ExitCode, string Output, string Error)> MigrateAsync(string cliStore, params string[] options)
    {
        using var output = new StringWriter();
        using var error = new StringWriter();
        var exitCode = await InvestCommand.RunAsync(
            ["invest", "migrate", "--from", cliStore, "--data", database.Paths.DataDirectory, .. options], output, error, Ct);
        return (exitCode, output.ToString(), error.ToString());
    }
}
