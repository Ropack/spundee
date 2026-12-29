using System.Net;
using System.Text;
using Spundee.Server.Investments;

namespace Spundee.Server.Tests;

public sealed class Trading212ClientTests : IDisposable
{
    private readonly FakeTrading212 api = new();
    private readonly FixedTime time = new(new DateTimeOffset(2030, 6, 1, 12, 0, 0, TimeSpan.Zero));
    private readonly List<TimeSpan> waits = [];

    public void Dispose() => api.Dispose();

    [Fact]
    public async Task Sends_only_get_requests_with_basic_auth_to_the_three_live_history_endpoints()
    {
        foreach (var kind in Enum.GetValues<HistoryKind>())
        {
            await ReadAllAsync(kind);
        }

        Assert.Equal(
            [FakeTrading212.Orders, FakeTrading212.Dividends, FakeTrading212.Transactions],
            api.Requests.Select(r => r.Uri.AbsolutePath));
        Assert.All(api.Requests, request =>
        {
            Assert.Equal(HttpMethod.Get, request.Method);
            Assert.Equal("https://live.trading212.com", request.Uri.GetLeftPart(UriPartial.Authority));
            Assert.Equal("Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes("fake-key:fake-secret")), request.Authorization);
        });
    }

    [Fact]
    public async Task Follows_next_page_paths_until_there_is_none()
    {
        api.Items[FakeTrading212.Transactions].AddRange(Enumerable.Range(0, 120).Select(i => FakeTrading212.Transaction($"T{i}")));

        var pages = await ReadAllAsync();

        Assert.Equal([50, 50, 20], pages.Select(p => p.Items.Count));
        Assert.Equal(["?limit=50", "?limit=50&cursor=50", "?limit=50&cursor=100"], api.Requests.Select(r => r.Uri.Query));
    }

    [Theory]
    [InlineData("https://evil.example/api/v0/equity/history/transactions?cursor=1")]
    [InlineData("//evil.example/api/v0/equity/history/transactions")]
    [InlineData("/api/v0/equity/orders?cursor=1")]
    [InlineData("/api/v0/equity/history/transactions/../../orders")]
    [InlineData("/api/v0/equity/history/transactionsX")]
    [InlineData("@evil.example/")]
    public async Task Never_sends_the_key_to_a_next_page_outside_the_endpoint(string next)
    {
        api.Intercept = _ => FakeTrading212.Response(HttpStatusCode.OK, $$"""{"items":[],"nextPagePath":"{{next}}"}""");

        await AssertFailsAsync(Trading212Exception.UnexpectedResponse);

        Assert.Single(api.Requests);
    }

    [Fact]
    public async Task Stops_when_the_next_page_repeats()
    {
        api.Intercept = _ => FakeTrading212.Response(
            HttpStatusCode.OK, $$"""{"items":[],"nextPagePath":"{{FakeTrading212.Transactions}}?cursor=7"}""");

        await AssertFailsAsync(Trading212Exception.UnexpectedResponse);

        Assert.Equal(2, api.Requests.Count);
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("[]")]
    [InlineData("""{"items":{}}""")]
    [InlineData("""{"items":[1]}""")]
    [InlineData("""{"items":[],"nextPagePath":5}""")]
    public async Task Rejects_a_body_of_another_shape(string body)
    {
        api.Intercept = _ => FakeTrading212.Response(HttpStatusCode.OK, body);

        await AssertFailsAsync(Trading212Exception.UnexpectedResponse);
    }

    [Fact]
    public async Task Waits_for_the_reset_before_the_next_request_when_the_window_is_used_up()
    {
        api.Intercept = _ => api.Requests.Count > 1 ? null : FakeTrading212.Response(
            HttpStatusCode.OK,
            $$"""{"items":[],"nextPagePath":"{{FakeTrading212.Transactions}}?limit=50&cursor=50"}""",
            ("x-ratelimit-remaining", "0"),
            Reset(seconds: 30));

        await ReadAllAsync();

        Assert.Equal([TimeSpan.FromSeconds(30.5)], waits);
    }

    [Fact]
    public async Task Waits_for_the_reset_after_429()
    {
        FailFirst(1, () => FakeTrading212.Response(HttpStatusCode.TooManyRequests, "", Reset(seconds: 10)));

        await ReadAllAsync();

        Assert.Equal([TimeSpan.FromSeconds(10.5)], waits);
        Assert.Equal(2, api.Requests.Count);
    }

    [Fact]
    public async Task Counts_the_wait_from_the_response_date_when_the_pc_clock_is_wrong()
    {
        // The PC is an hour behind: against its own clock the reset would be an hour away.
        var serverNow = time.Now + TimeSpan.FromHours(1);
        FailFirst(1, () =>
        {
            var response = FakeTrading212.Response(HttpStatusCode.TooManyRequests, "", Reset(seconds: 3610));
            response.Headers.Date = serverNow;
            return response;
        });

        await ReadAllAsync();

        Assert.Equal([TimeSpan.FromSeconds(10.5)], waits);
    }

    [Fact]
    public async Task Stops_instead_of_asking_too_early_when_the_reset_is_far_away()
    {
        FailFirst(1, () => FakeTrading212.Response(HttpStatusCode.TooManyRequests, "", Reset(seconds: 3600)));

        await AssertFailsAsync(Trading212Exception.RateLimited);

        Assert.Single(api.Requests);
        Assert.Empty(waits);
    }

    [Fact]
    public async Task Backs_off_after_429_without_headers_and_gives_up()
    {
        FailFirst(int.MaxValue, () => FakeTrading212.Response(HttpStatusCode.TooManyRequests));

        await AssertFailsAsync(Trading212Exception.RateLimited);

        Assert.Equal([2, 4, 8, 16, 32, 60], waits.Select(w => (int)w.TotalSeconds));
        Assert.Equal(Trading212Client.MaxRetries + 1, api.Requests.Count);
    }

    [Fact]
    public async Task Retries_server_errors_network_errors_and_timeouts()
    {
        api.Intercept = _ => api.Requests.Count switch
        {
            1 => FakeTrading212.Response(HttpStatusCode.BadGateway),
            2 => throw new HttpRequestException("connection reset"),
            3 => throw new TaskCanceledException("timeout"),
            _ => null,
        };

        await ReadAllAsync();

        Assert.Equal(4, api.Requests.Count);
    }

    [Theory]
    [InlineData(HttpStatusCode.Unauthorized, Trading212Exception.Unauthorized)]
    [InlineData(HttpStatusCode.Forbidden, Trading212Exception.ScopeMissing)]
    [InlineData(HttpStatusCode.NotFound, Trading212Exception.HttpError)]
    [InlineData(HttpStatusCode.Redirect, Trading212Exception.HttpError)]
    public async Task Fails_at_once_on_other_errors_without_quoting_the_body_or_the_key(HttpStatusCode status, string code)
    {
        api.Intercept = _ => FakeTrading212.Response(status, "echo fake-key fake-secret");

        var exception = await AssertFailsAsync(code);

        Assert.Single(api.Requests);
        Assert.DoesNotContain("fake-", exception.ToString(), StringComparison.Ordinal);
        Assert.DoesNotContain("fake-", new Trading212Credentials("fake-key", "fake-secret").ToString(), StringComparison.Ordinal);
    }

    private (string Name, string Value) Reset(int seconds) =>
        ("x-ratelimit-reset", $"{(time.Now + TimeSpan.FromSeconds(seconds)).ToUnixTimeSeconds()}");

    private void FailFirst(int count, Func<HttpResponseMessage> response) =>
        api.Intercept = _ => api.Requests.Count <= count ? response() : null;

    private async Task<Trading212Exception> AssertFailsAsync(string code)
    {
        var exception = await Assert.ThrowsAsync<Trading212Exception>(() => ReadAllAsync());
        Assert.Equal(code, exception.Code);
        return exception;
    }

    private async Task<List<HistoryPage>> ReadAllAsync(HistoryKind kind = HistoryKind.Transaction)
    {
        var client = api.Client(time, (wait, _) =>
        {
            waits.Add(wait);
            time.Now += wait;
            return Task.CompletedTask;
        });
        var pages = new List<HistoryPage>();
        await foreach (var page in client.ReadPagesAsync(kind, TestContext.Current.CancellationToken))
        {
            pages.Add(page);
        }

        return pages;
    }
}
