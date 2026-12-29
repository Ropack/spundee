using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;

namespace Spundee.Server.Investments;

/// <summary>The Trading 212 API key and secret.</summary>
internal sealed class Trading212Credentials(string key, string secret)
{
    /// <summary>The HTTP Basic value both are used for.</summary>
    public AuthenticationHeaderValue ToHeader() =>
        new("Basic", Convert.ToBase64String(Encoding.UTF8.GetBytes($"{key}:{secret}")));

    // Never the values, so an accidental interpolation into a message cannot leak them.
    public override string ToString() => $"{nameof(Trading212Credentials)}(redacted)";
}

/// <summary>One page of a history endpoint, items newest first.</summary>
internal sealed record HistoryPage(IReadOnlyList<JsonElement> Items, string? NextPagePath);

/// <summary>
/// Read-only client for the Trading 212 Public API v0, a port of <c>t212_client.dart</c> (ADR-0020).
/// It has GET requests to the three history endpoints of the live host only. There is deliberately
/// no code for orders, exports or any other write, whatever scopes the key has.
/// </summary>
/// <remarks>Use one instance per sync: it carries the rate limit window from one request to the next.</remarks>
internal sealed class Trading212Client(
    HttpClient http,
    Trading212Credentials credentials,
    TimeProvider time,
    Func<TimeSpan, CancellationToken, Task>? delay = null)
{
    /// <summary>Name of the <see cref="IHttpClientFactory"/> client.</summary>
    public const string HttpClientName = "trading212";

    public const int MaxRetries = 6;

    private const int PageSize = 50;

    /// <summary>The only host the key is ever sent to. Not configurable on purpose.</summary>
    private static readonly Uri Live = new("https://live.trading212.com");

    /// <summary>
    /// Longest wait for a rate limit window (they last about a minute). A longer one is not cut
    /// short, which would ask too early, but ends the sync; the next run continues.
    /// </summary>
    private static readonly TimeSpan MaxWait = TimeSpan.FromMinutes(5);

    private readonly Func<TimeSpan, CancellationToken, Task> delay =
        delay ?? ((wait, cancellationToken) => Task.Delay(wait, time, cancellationToken));

    /// <summary>When the used-up rate limit window allows the next request.</summary>
    private DateTimeOffset? notBefore;

    /// <summary>
    /// Reads the pages of one history, newest first, as the API returns them. The caller may stop
    /// early. A cursor that repeats fails, so it cannot loop forever.
    /// </summary>
    public async IAsyncEnumerable<HistoryPage> ReadPagesAsync(
        HistoryKind kind, [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        var endpoint = Endpoint(kind);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        string? path = $"{endpoint}?limit={PageSize}";
        while (path is not null)
        {
            if (!seen.Add(path))
            {
                throw Unexpected($"the same \"nextPagePath\" twice for {endpoint}");
            }

            var page = await GetPageAsync(endpoint, Resolve(endpoint, path), cancellationToken);
            yield return page;
            path = page.NextPagePath;
        }
    }

    private static string Endpoint(HistoryKind kind) => kind switch
    {
        HistoryKind.Trade => "/api/v0/equity/history/orders",
        HistoryKind.Dividend => "/api/v0/equity/history/dividends",
        HistoryKind.Transaction => "/api/v0/equity/history/transactions",
        _ => throw new UnreachableException(),
    };

    // Accepts only a relative path on the same endpoint, so the key is never sent to another host
    // or path, whatever nextPagePath contains.
    private static Uri Resolve(string endpoint, string path)
    {
        if ((path == endpoint || path.StartsWith(endpoint + "?", StringComparison.Ordinal))
            && Uri.TryCreate(Live, path, out var uri)
            && uri.Host == Live.Host
            && uri.Scheme == Uri.UriSchemeHttps
            && uri.AbsolutePath == endpoint)
        {
            return uri;
        }

        throw Unexpected($"a next page path outside {endpoint}");
    }

    private async Task<HistoryPage> GetPageAsync(string endpoint, Uri uri, CancellationToken cancellationToken)
    {
        var body = await GetAsync(endpoint, uri, cancellationToken);
        JsonElement page;
        try
        {
            page = JsonSerializer.Deserialize<JsonElement>(body);
        }
        catch (JsonException)
        {
            throw Unexpected($"something that is not JSON for {endpoint}");
        }

        if (page.ValueKind != JsonValueKind.Object
            || !page.TryGetProperty("items", out var items)
            || items.ValueKind != JsonValueKind.Array)
        {
            throw Unexpected($"no \"items\" list for {endpoint}");
        }

        if (items.EnumerateArray().Any(item => item.ValueKind != JsonValueKind.Object))
        {
            throw Unexpected($"an item that is not an object for {endpoint}");
        }

        string? next = null;
        if (page.TryGetProperty("nextPagePath", out var nextValue) && nextValue.ValueKind != JsonValueKind.Null)
        {
            next = nextValue.ValueKind == JsonValueKind.String
                ? nextValue.GetString()
                : throw Unexpected("a \"nextPagePath\" that is not text");
        }

        return new HistoryPage([.. items.EnumerateArray()], next);
    }

    private async Task<byte[]> GetAsync(string endpoint, Uri uri, CancellationToken cancellationToken)
    {
        for (var attempt = 0; ; attempt++)
        {
            await WaitForWindowAsync(cancellationToken);

            HttpStatusCode status;
            try
            {
                using var request = new HttpRequestMessage(HttpMethod.Get, uri);
                request.Headers.Authorization = credentials.ToHeader();
                request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
                using var response = await http.SendAsync(request, cancellationToken);
                status = response.StatusCode;
                ReadRateLimit(response);
                if (status == HttpStatusCode.OK)
                {
                    return await response.Content.ReadAsByteArrayAsync(cancellationToken);
                }
            }
            catch (Exception exception) when (exception is HttpRequestException or IOException
                || (exception is OperationCanceledException && !cancellationToken.IsCancellationRequested))
            {
                if (attempt >= MaxRetries)
                {
                    throw new Trading212Exception(
                        Trading212Exception.NetworkError,
                        $"Could not reach Trading 212 ({endpoint}) after {attempt + 1} attempts.");
                }

                await BackOffAsync(attempt, cancellationToken);
                continue;
            }

            var retryable = status is HttpStatusCode.TooManyRequests or HttpStatusCode.RequestTimeout || (int)status >= 500;
            if (!retryable || attempt >= MaxRetries)
            {
                throw Failure(endpoint, status, attempt + 1);
            }

            // After a 429 with a reset time, WaitForWindowAsync waits instead.
            if (notBefore is null)
            {
                await BackOffAsync(attempt, cancellationToken);
            }
        }
    }

    private static Trading212Exception Failure(string endpoint, HttpStatusCode status, int attempts) => status switch
    {
        HttpStatusCode.Unauthorized => new(
            Trading212Exception.Unauthorized,
            "Trading 212 rejected the stored API key (401). The owner checks the key in the Trading 212 app and sets both secrets again."),
        HttpStatusCode.Forbidden => new(
            Trading212Exception.ScopeMissing,
            $"The API key may not read {endpoint} (403). The owner creates a key with the three history scopes."),
        HttpStatusCode.TooManyRequests => new(
            Trading212Exception.RateLimited,
            $"Trading 212 still answered 429 for {endpoint} after {attempts} attempts."),
        _ => new(
            Trading212Exception.HttpError,
            $"Trading 212 answered {(int)status} for {endpoint} (attempts: {attempts})."),
    };

    /// <summary>
    /// Reads <c>x-ratelimit-remaining</c> and <c>x-ratelimit-reset</c> (Unix seconds). When nothing
    /// is left in the window, the next request waits for the reset. The wait is counted from the
    /// response's own <c>Date</c>, so a wrong PC clock does not matter.
    /// </summary>
    private void ReadRateLimit(HttpResponseMessage response)
    {
        notBefore = null;
        var exhausted = response.StatusCode == HttpStatusCode.TooManyRequests
            || Header(response, "x-ratelimit-remaining") is <= 0;
        if (exhausted && Header(response, "x-ratelimit-reset") is >= 0 and <= 253402300799 and var reset)
        {
            var now = time.GetUtcNow();
            var wait = DateTimeOffset.FromUnixTimeSeconds(reset) - (response.Headers.Date ?? now);
            notBefore = now + wait + TimeSpan.FromMilliseconds(500);
        }
    }

    private static long? Header(HttpResponseMessage response, string name) =>
        response.Headers.TryGetValues(name, out var values)
        && long.TryParse(values.First(), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value)
            ? value
            : null;

    private async Task WaitForWindowAsync(CancellationToken cancellationToken)
    {
        if (notBefore is not { } until)
        {
            return;
        }

        var wait = until - time.GetUtcNow();
        if (wait > MaxWait)
        {
            throw new Trading212Exception(
                Trading212Exception.RateLimited,
                "Trading 212 asks to wait longer than a rate limit window lasts; stopped until the next run.");
        }

        notBefore = null;
        if (wait > TimeSpan.Zero)
        {
            await delay(wait, cancellationToken);
        }
    }

    private Task BackOffAsync(int attempt, CancellationToken cancellationToken) =>
        delay(TimeSpan.FromSeconds(Math.Min(60, 2 << attempt)), cancellationToken);

    private static Trading212Exception Unexpected(string what) =>
        new(Trading212Exception.UnexpectedResponse, $"Trading 212 returned {what}.");
}
