using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using System.Web;
using Spundee.Server.Investments;

namespace Spundee.Server.Tests;

/// <summary>A fake Trading 212 history API over made-up items, newest first. Records every request.</summary>
internal sealed class FakeTrading212 : HttpMessageHandler
{
    public const string Orders = "/api/v0/equity/history/orders";
    public const string Dividends = "/api/v0/equity/history/dividends";
    public const string Transactions = "/api/v0/equity/history/transactions";

    public Dictionary<string, List<string>> Items { get; } = new()
    {
        [Orders] = [],
        [Dividends] = [],
        [Transactions] = [],
    };

    public List<(HttpMethod Method, Uri Uri, string? Authorization)> Requests { get; } = [];

    /// <summary>Returns a response to send instead of the normal one, or null. May throw, like a network error.</summary>
    public Func<HttpRequestMessage, HttpResponseMessage?>? Intercept { get; set; }

    /// <summary>The history of <c>packages/spundee_invest/test/fixtures/server/api_history.json</c>.</summary>
    public static FakeTrading212 FromFixture()
    {
        var history = JsonNode.Parse(File.ReadAllText(FixturePath("api_history.json")))!;
        var fake = new FakeTrading212();
        fake.Items[Orders].AddRange(history["orders"]!.AsArray().Select(item => item!.ToJsonString()));
        fake.Items[Dividends].AddRange(history["dividends"]!.AsArray().Select(item => item!.ToJsonString()));
        fake.Items[Transactions].AddRange(history["transactions"]!.AsArray().Select(item => item!.ToJsonString()));
        return fake;
    }

    public static string FixturePath(string name) => Path.Combine(AppContext.BaseDirectory, "Trading212Fixtures", name);

    public static string Transaction(string reference, string amount = "5") =>
        $$"""{"reference":"{{reference}}","type":"DEPOSIT","amount":{{amount}},"currency":"EUR","dateTime":"2030-02-01T09:00:00Z"}""";

    public Trading212Client Client(TimeProvider? time = null, Func<TimeSpan, CancellationToken, Task>? delay = null) => new(
        new HttpClient(this, disposeHandler: false),
        new Trading212Credentials("fake-key", "fake-secret"),
        time ?? TimeProvider.System,
        delay ?? ((_, _) => Task.CompletedTask));

    public static HttpResponseMessage Response(HttpStatusCode status, string body = "", params (string Name, string Value)[] headers)
    {
        var response = new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        foreach (var (name, value) in headers)
        {
            response.Headers.Add(name, value);
        }

        return response;
    }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var uri = request.RequestUri!;
        Requests.Add((request.Method, uri, request.Headers.Authorization?.ToString()));
        if (Intercept?.Invoke(request) is { } intercepted)
        {
            return Task.FromResult(intercepted);
        }

        var query = HttpUtility.ParseQueryString(uri.Query);
        var limit = int.Parse(query["limit"]!, CultureInfo.InvariantCulture);
        var cursor = int.Parse(query["cursor"] ?? "0", CultureInfo.InvariantCulture);
        var items = Items[uri.AbsolutePath];
        var next = cursor + limit < items.Count ? $"\"{uri.AbsolutePath}?limit={limit}&cursor={cursor + limit}\"" : "null";
        var body = $$"""{"items":[{{string.Join(',', items.Skip(cursor).Take(limit))}}],"nextPagePath":{{next}}}""";
        return Task.FromResult(Response(HttpStatusCode.OK, body, ("x-ratelimit-remaining", "19"), ("x-ratelimit-reset", "0")));
    }
}

/// <summary>A clock that stands still unless moved.</summary>
internal sealed class FixedTime(DateTimeOffset now) : TimeProvider
{
    public DateTimeOffset Now { get; set; } = now;

    public override DateTimeOffset GetUtcNow() => Now;
}
