using System.Net;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Data;
using Spundee.Server.Investments;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

/// <summary><c>GET /api/invest/trades</c> (TREK-122) with made-up trades.</summary>
public sealed class TradeEndpointsTests
{
    private const string Path = "/api/invest/trades";
    private const string PartnerSubject = "100000000000000000002";

    [Fact]
    public async Task Owner_gets_the_trades_from_a_web_session_and_a_token()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);
        await SeedAsync(server, Trade("1", "2030-05-01T10:00:00.000Z"));
        var tokens = await AuthTestServer.SignInAsync(browser, "spundee-app", AppRedirectUri, "openid api");
        using var bearerRequest = new HttpRequestMessage(HttpMethod.Get, Path);
        bearerRequest.Headers.Authorization = new("Bearer", tokens.GetProperty("access_token").GetString());

        using var session = await WebRequestAsync(browser, Path);
        using var bearer = await browser.SendAsync(bearerRequest, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, session.StatusCode);
        Assert.Equal(HttpStatusCode.OK, bearer.StatusCode);
        Assert.Equal("no-store", session.Headers.CacheControl?.ToString());
    }

    [Fact]
    public async Task Other_allow_listed_account_gets_403()
    {
        await using var server = new AuthTestServer(allowedSubjects: [OwnerSubject, PartnerSubject]);
        server.Google.Subject = PartnerSubject;
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);
        await SeedAsync(server, Trade("1", "2030-05-01T10:00:00.000Z"));

        using var response = await WebRequestAsync(browser, Path);

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.Empty(await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task Without_a_session_the_answer_is_401()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var anonymous = await WebRequestAsync(browser, Path);
        await SignInAsync(browser);
        using var noCsrf = await WebRequestAsync(browser, Path, csrf: false);

        Assert.Equal(HttpStatusCode.Unauthorized, anonymous.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, noCsrf.StatusCode);
    }

    [Fact]
    public async Task Numbers_of_a_trade_are_text_and_the_newest_comes_first()
    {
        var page = await GetAsync(
            "",
            Trade("1", "2030-01-01T10:00:00.000Z", quantity: "0.0000001", netValue: "0.30000000000000004"),
            Trade("2", "2030-02-01T10:00:00.000Z"));

        var items = page.GetProperty("items");
        Assert.Equal(["api:2", "api:1"], items.EnumerateArray().Select(i => i.GetProperty("id").GetString()));
        Assert.Equal("0.0000001", items[1].GetProperty("quantity").GetString());
        Assert.Equal("0.30000000000000004", items[1].GetProperty("netValue").GetString());
        Assert.Equal(JsonValueKind.String, items[1].GetProperty("price").ValueKind);
        Assert.Equal(JsonValueKind.Null, items[1].GetProperty("realisedPnl").ValueKind);
        Assert.Equal(2, page.GetProperty("totalCount").GetInt32());
    }

    [Fact]
    public async Task Pages_cut_the_list_but_not_the_totals()
    {
        var trades = Enumerable.Range(1, 5)
            .Select(i => Trade($"{i}", $"2030-01-0{i}T10:00:00.000Z", netValue: "0.1"))
            .ToArray();

        var page = await GetAsync("?page=2&pageSize=2", trades);
        var beyond = await GetAsync("?page=9&pageSize=2", trades);

        Assert.Equal(["api:3", "api:2"], Ids(page));
        Assert.Equal(5, page.GetProperty("totalCount").GetInt32());
        Assert.Equal("0.5", Assert.Single(page.GetProperty("totals").EnumerateArray()).GetProperty("netValue").GetString());
        Assert.Empty(Ids(beyond));
        Assert.Equal(5, beyond.GetProperty("totalCount").GetInt32());
    }

    [Fact]
    public async Task Year_is_the_one_in_Prague()
    {
        Trade[] trades =
        [
            Trade("last-of-2029", "2029-12-31T22:59:59.999Z"),
            Trade("first-of-2030", "2029-12-31T23:00:00.000Z"),
            Trade("summer", "2030-07-01T10:00:00.000Z"),
            Trade("first-of-2031", "2030-12-31T23:00:00.000Z"),
        ];

        var page = await GetAsync("?year=2030", trades);

        Assert.Equal(["api:summer", "api:first-of-2030"], Ids(page));
        Assert.Equal([2031, 2030, 2029], page.GetProperty("years").EnumerateArray().Select(y => y.GetInt32()));
    }

    [Theory]
    [InlineData("?search=xs0000000002", "api:2")]
    [InlineData("?search=ACME", "api:1")]
    [InlineData("?search=%C5%A1koda", "api:2")]
    [InlineData("?search=%20fake1%20", "api:1")]
    [InlineData("?search=%25", "")]
    [InlineData("?side=SELL", "api:2")]
    [InlineData("?side=BUY&search=koda", "")]
    public async Task Filters_narrow_the_list(string query, string expected)
    {
        var page = await GetAsync(
            query,
            Trade("1", "2030-01-01T10:00:00.000Z", isin: "XS0000000001", ticker: "FAKE1", name: "Acme Corp"),
            Trade("2", "2030-01-02T10:00:00.000Z", side: "SELL", isin: "XS0000000002", ticker: "FAKE2", name: "Škoda Test"));

        Assert.Equal(expected.Split(',', StringSplitOptions.RemoveEmptyEntries), Ids(page));
        Assert.Equal(Ids(page).Count, page.GetProperty("totalCount").GetInt32());
    }

    [Fact]
    public async Task Totals_are_exact_per_currency_and_side_and_leave_splits_out()
    {
        var page = await GetAsync(
            "",
            Trade("1", "2030-01-01T10:00:00.000Z", netValue: "0.1"),
            Trade("2", "2030-01-02T10:00:00.000Z", netValue: "0.2"),
            Trade("3", "2030-01-03T10:00:00.000Z", netValue: null),
            Trade("4", "2030-01-04T10:00:00.000Z", side: "SELL", netValue: "100.5", realisedPnl: "-1.25"),
            Trade("5", "2030-01-05T10:00:00.000Z", netValue: "7", currency: "CZK"),
            Trade("6", "2030-01-06T10:00:00.000Z", netValue: "999", fillType: "STOCK_SPLIT"));

        var totals = page.GetProperty("totals").EnumerateArray()
            .Select(t => string.Join(
                ' ',
                t.GetProperty("currency").GetString(),
                t.GetProperty("side").GetString(),
                t.GetProperty("count").GetInt32(),
                t.GetProperty("netValue").GetString(),
                t.GetProperty("realisedPnl").GetString() ?? "-",
                t.GetProperty("withoutNetValue").GetInt32()));

        Assert.Equal(["CZK BUY 1 7 - 0", "EUR BUY 3 0.3 - 1", "EUR SELL 1 100.5 -1.25 0"], totals);
        Assert.Equal(1, page.GetProperty("otherFillCount").GetInt32());
        Assert.Equal(6, page.GetProperty("totalCount").GetInt32());
    }

    [Theory]
    [InlineData("?page=0")]
    [InlineData("?pageSize=0")]
    [InlineData("?pageSize=201")]
    [InlineData("?page=2147483647")]
    [InlineData("?year=1")]
    [InlineData("?year=abc")]
    [InlineData("?side=buy")]
    public async Task Bad_parameters_get_400(string query)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        using var response = await WebRequestAsync(browser, Path + query);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
    }

    [Theory]
    [InlineData(100, HttpStatusCode.OK)]
    [InlineData(101, HttpStatusCode.BadRequest)]
    public async Task Search_has_a_length_limit(int length, HttpStatusCode expected)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        using var response = await WebRequestAsync(browser, $"{Path}?search={new string('a', length)}");

        Assert.Equal(expected, response.StatusCode);
    }

    private static List<string?> Ids(JsonElement page) =>
        [.. page.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("id").GetString())];

    private static async Task<JsonElement> GetAsync(string query, params Trade[] trades)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);
        await SeedAsync(server, trades);

        using var response = await WebRequestAsync(browser, Path + query);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return await ReadJsonAsync<JsonElement>(response);
    }

    private static async Task SignInAsync(HttpClient browser) => await WebSignInAsync(browser);

    private static async Task SeedAsync(AuthTestServer server, params Trade[] trades)
    {
        await using var scope = server.Factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        db.Set<Trade>().AddRange(trades);
        await db.SaveChangesAsync(TestContext.Current.CancellationToken);
    }

    private static Trade Trade(
        string id,
        string filledAtUtc,
        string side = "BUY",
        string isin = "XS0000000001",
        string ticker = "FAKE1",
        string name = "Acme Corp",
        string quantity = "2",
        string? netValue = "10",
        string? realisedPnl = null,
        string currency = "EUR",
        string fillType = "TRADE") => new()
        {
            Id = "api:" + id,
            ApiKey = id,
            MatchKey = "trade|" + id,
            Side = side,
            FillType = fillType,
            Isin = isin,
            Ticker = ticker,
            Name = name,
            Quantity = quantity,
            Price = "5",
            InstrumentCurrency = "USD",
            AccountCurrency = currency,
            NetValue = netValue,
            RealisedPnl = realisedPnl,
            FilledAtUtc = filledAtUtc,
        };
}
