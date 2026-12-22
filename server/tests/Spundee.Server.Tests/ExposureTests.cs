using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Spundee.Server.Exposure;

namespace Spundee.Server.Tests;

/// <summary>
/// Running behind the tunnel (TREK-108): forwarded headers only from loopback, host filtering,
/// HSTS and security headers, rate limiting and the request log.
/// </summary>
/// <remarks>
/// The test server has no connection address, so a startup filter sets it from the
/// <c>X-Test-Remote-Ip</c> header before the server's pipeline runs, and serves
/// <c>/test/echo</c> (what the pipeline saw) and <c>/test/sign-in</c> (an endpoint with the
/// sign-in rate limiting policy) after it.
/// </remarks>
public sealed class ExposureTests
{
    private const string RemoteIpHeader = "X-Test-Remote-Ip";
    private const string PublicHost = "spundee.example";

    [Fact]
    public async Task Forwarded_scheme_and_address_are_used_from_loopback()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory);

        var echo = await EchoAsync(client, "127.0.0.1", ("X-Forwarded-For", "203.0.113.7"), ("X-Forwarded-Proto", "https"));

        Assert.Equal("https", echo.Scheme);
        Assert.Equal("203.0.113.7", echo.RemoteIp);
    }

    [Fact]
    public async Task Forwarded_headers_are_used_from_ipv6_loopback()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory);

        var echo = await EchoAsync(client, "::1", ("X-Forwarded-For", "203.0.113.7"), ("X-Forwarded-Proto", "https"));

        Assert.Equal("https", echo.Scheme);
        Assert.Equal("203.0.113.7", echo.RemoteIp);
    }

    [Fact]
    public async Task Forwarded_headers_are_ignored_from_any_other_address()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory);

        var echo = await EchoAsync(client, "192.0.2.10", ("X-Forwarded-For", "203.0.113.7"), ("X-Forwarded-Proto", "https"));

        Assert.Equal("http", echo.Scheme);
        Assert.Equal("192.0.2.10", echo.RemoteIp);
    }

    [Fact]
    public async Task Only_the_address_appended_by_the_tunnel_counts()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory);

        // The client sent "X-Forwarded-For: 10.0.0.1"; the tunnel appended the real address.
        var echo = await EchoAsync(client, "127.0.0.1", ("X-Forwarded-For", "10.0.0.1, 203.0.113.7"));

        Assert.Equal("203.0.113.7", echo.RemoteIp);
    }

    [Fact]
    public async Task Forwarded_host_is_ignored()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory);

        var echo = await EchoAsync(client, "127.0.0.1", ("X-Forwarded-Host", "evil.example"));

        Assert.Equal("localhost", echo.Host);
    }

    [Fact]
    public async Task Cloudflare_client_address_header_is_used_when_configured()
    {
        await using var factory = new SpundeeServerFactory(settings: new Dictionary<string, string>
        {
            ["Spundee:Exposure:ClientIpHeader"] = ExposureSettings.CloudflareClientIpHeader,
        });
        using var client = TestClient(factory);

        var echo = await EchoAsync(
            client,
            "127.0.0.1",
            ("X-Forwarded-For", "10.0.0.1"),
            ("CF-Connecting-IP", "203.0.113.8"),
            ("X-Forwarded-Proto", "https"));

        Assert.Equal("203.0.113.8", echo.RemoteIp);
        Assert.Equal("https", echo.Scheme);
    }

    [Fact]
    public async Task Configured_known_proxy_is_trusted()
    {
        await using var factory = new SpundeeServerFactory(settings: new Dictionary<string, string>
        {
            ["Spundee:Exposure:KnownProxies:0"] = "172.17.0.1",
        });
        using var client = TestClient(factory);

        var echo = await EchoAsync(client, "172.17.0.1", ("X-Forwarded-For", "203.0.113.7"));

        Assert.Equal("203.0.113.7", echo.RemoteIp);
    }

    [Theory]
    [InlineData("localhost", HttpStatusCode.OK)]
    [InlineData(PublicHost, HttpStatusCode.OK)]
    [InlineData("evil.example", HttpStatusCode.BadRequest)]
    [InlineData("other.ts.net", HttpStatusCode.BadRequest)]
    public async Task Only_allowed_hosts_are_served(string host, HttpStatusCode expected)
    {
        await using var factory = PublicFactory();
        using var client = TestClient(factory, host);

        using var response = await SendAsync(client, "/health", "127.0.0.1");

        Assert.Equal(expected, response.StatusCode);
    }

    [Fact]
    public async Task Shipped_settings_reject_an_unknown_host()
    {
        await using var factory = new SpundeeServerFactory("Production");
        using var client = TestClient(factory, PublicHost);

        using var response = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-Proto", "https"));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
    }

    [Fact]
    public async Task Hsts_is_sent_on_forwarded_https_only()
    {
        await using var factory = PublicFactory();
        using var client = TestClient(factory, PublicHost);

        using var https = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-Proto", "https"));
        using var http = await SendAsync(client, "/health", "127.0.0.1");
        using var spoofed = await SendAsync(client, "/health", "192.0.2.10", ("X-Forwarded-Proto", "https"));

        Assert.Equal(HttpStatusCode.OK, https.StatusCode);
        Assert.Contains("max-age=31536000", https.Headers.GetValues("Strict-Transport-Security").Single(), StringComparison.Ordinal);
        Assert.False(http.Headers.Contains("Strict-Transport-Security"));
        Assert.False(spoofed.Headers.Contains("Strict-Transport-Security"));
    }

    [Fact]
    public async Task Security_headers_are_set()
    {
        await using var factory = PublicFactory();
        using var client = TestClient(factory, PublicHost);

        using var response = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-Proto", "https"));

        Assert.Equal("nosniff", response.Headers.GetValues("X-Content-Type-Options").Single());
        Assert.Equal("DENY", response.Headers.GetValues("X-Frame-Options").Single());
        Assert.Equal("no-referrer", response.Headers.GetValues("Referrer-Policy").Single());
    }

    [Fact]
    public async Task Requests_are_limited_per_forwarded_client_address()
    {
        await using var factory = new SpundeeServerFactory(settings: Limits(perIp: 3));
        using var client = TestClient(factory);

        for (var i = 0; i < 3; i++)
        {
            using var allowed = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-For", "203.0.113.7"));
            Assert.Equal(HttpStatusCode.OK, allowed.StatusCode);
        }

        using var limited = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-For", "203.0.113.7"));
        using var otherClient = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-For", "203.0.113.8"));

        Assert.Equal(HttpStatusCode.TooManyRequests, limited.StatusCode);
        Assert.True(limited.Headers.Contains("Retry-After"));
        Assert.Equal(HttpStatusCode.OK, otherClient.StatusCode);
    }

    [Fact]
    public async Task Spoofed_forwarded_address_does_not_escape_the_limit()
    {
        await using var factory = new SpundeeServerFactory(settings: Limits(perIp: 2));
        using var client = TestClient(factory);

        var statuses = new List<HttpStatusCode>();
        foreach (var spoofed in new[] { "198.51.100.1", "198.51.100.2", "198.51.100.3" })
        {
            using var response = await SendAsync(client, "/health", "192.0.2.10", ("X-Forwarded-For", spoofed));
            statuses.Add(response.StatusCode);
        }

        Assert.Equal([HttpStatusCode.OK, HttpStatusCode.OK, HttpStatusCode.TooManyRequests], statuses);
    }

    [Fact]
    public async Task Sign_in_policy_is_stricter_per_client_address()
    {
        await using var factory = new SpundeeServerFactory(settings: Limits(perIp: 1000, signIn: 2));
        using var client = TestClient(factory);

        var statuses = new List<HttpStatusCode>();
        for (var i = 0; i < 3; i++)
        {
            using var response = await SendAsync(client, "/test/sign-in", "127.0.0.1", ("X-Forwarded-For", "203.0.113.7"));
            statuses.Add(response.StatusCode);
        }

        using var otherClient = await SendAsync(client, "/test/sign-in", "127.0.0.1", ("X-Forwarded-For", "203.0.113.8"));
        using var otherEndpoint = await SendAsync(client, "/health", "127.0.0.1", ("X-Forwarded-For", "203.0.113.7"));

        Assert.Equal([HttpStatusCode.OK, HttpStatusCode.OK, HttpStatusCode.TooManyRequests], statuses);
        Assert.Equal(HttpStatusCode.OK, otherClient.StatusCode);
        Assert.Equal(HttpStatusCode.OK, otherEndpoint.StatusCode);
    }

    [Fact]
    public async Task Request_log_has_path_and_client_address_but_no_query_or_headers()
    {
        var logs = new CapturingLoggerProvider();
        await using var factory = new SpundeeServerFactory();
        using var client = TestClient(factory, configure: builder => builder.ConfigureLogging(l => l.AddProvider(logs)));

        using var request = new HttpRequestMessage(HttpMethod.Get, "/health?code=secret-code-123");
        request.Headers.Add(RemoteIpHeader, "127.0.0.1");
        request.Headers.Add("X-Forwarded-For", "203.0.113.7");
        request.Headers.Add("Authorization", "Bearer secret-token-456");
        request.Headers.Add("Cookie", "__Host-session=secret-cookie-789");
        using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);

        var entries = logs.Entries.Where(e => e.Category.EndsWith("HttpLoggingMiddleware", StringComparison.Ordinal)).ToList();
        var entry = Assert.Single(entries);
        Assert.Contains("/health", entry.Text, StringComparison.Ordinal);
        Assert.Contains("203.0.113.7", entry.Text, StringComparison.Ordinal);
        foreach (var text in logs.Entries.Select(e => e.Text))
        {
            Assert.DoesNotContain("secret-", text, StringComparison.Ordinal);
        }
    }

    private static SpundeeServerFactory PublicFactory() => new("Production", settings: new Dictionary<string, string>
    {
        ["AllowedHosts"] = $"localhost;{PublicHost}",
    });

    private static Dictionary<string, string> Limits(int perIp, int signIn = 10) => new()
    {
        // A long window so a test never crosses a window boundary.
        ["Spundee:Exposure:RateLimit:WindowSeconds"] = "3600",
        ["Spundee:Exposure:RateLimit:PermitsPerIp"] = perIp.ToString(System.Globalization.CultureInfo.InvariantCulture),
        ["Spundee:Exposure:RateLimit:SignInPermitsPerIp"] = signIn.ToString(System.Globalization.CultureInfo.InvariantCulture),
    };

    private static HttpClient TestClient(SpundeeServerFactory factory, string host = "localhost", Action<IWebHostBuilder>? configure = null) =>
        factory
            .WithWebHostBuilder(builder =>
            {
                builder.ConfigureTestServices(services => services.AddSingleton<IStartupFilter, TestConnectionFilter>());
                configure?.Invoke(builder);
            })
            .CreateClient(new WebApplicationFactoryClientOptions { BaseAddress = new Uri($"http://{host}") });

    private static async Task<HttpResponseMessage> SendAsync(
        HttpClient client,
        string path,
        string remoteIp,
        params (string Name, string Value)[] headers)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, path);
        request.Headers.Add(RemoteIpHeader, remoteIp);
        foreach (var (name, value) in headers)
        {
            request.Headers.TryAddWithoutValidation(name, value);
        }

        return await client.SendAsync(request, TestContext.Current.CancellationToken);
    }

    private static async Task<Echo> EchoAsync(HttpClient client, string remoteIp, params (string Name, string Value)[] headers)
    {
        using var response = await SendAsync(client, "/test/echo", remoteIp, headers);
        response.EnsureSuccessStatusCode();
        return (await response.Content.ReadFromJsonAsync<Echo>(TestContext.Current.CancellationToken))!;
    }

    private sealed record Echo(string Scheme, string Host, string? RemoteIp);

    private sealed class TestConnectionFilter : IStartupFilter
    {
        private static readonly Endpoint AnonymousProbe = new(
            requestDelegate: null,
            new EndpointMetadataCollection(new AllowAnonymousAttribute()),
            "Test probe");

        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app =>
        {
            app.Use((context, nextMiddleware) =>
            {
                if (context.Request.Headers.TryGetValue(RemoteIpHeader, out var remoteIp))
                {
                    context.Connection.RemoteIpAddress = IPAddress.Parse(remoteIp.ToString());
                    context.Request.Headers.Remove(RemoteIpHeader);
                }

                // The probes below have no endpoint of the server, so its fallback authorization
                // policy (TREK-26) would answer 401: mark them anonymous. Routing keeps an
                // endpoint that is already set.
                if (context.Request.Path.StartsWithSegments("/test"))
                {
                    context.SetEndpoint(AnonymousProbe);
                }

                return nextMiddleware(context);
            });

            // The server's pipeline, forwarded headers and rate limiter included.
            next(app);

            // Reached only when the server has no endpoint for the path.
            app.Map("/test/echo", echo => echo.Run(context => context.Response.WriteAsJsonAsync(new Echo(
                context.Request.Scheme,
                context.Request.Host.Value ?? string.Empty,
                context.Connection.RemoteIpAddress?.ToString()))));
            app.Map("/test/sign-in", signIn =>
            {
                // Let this branch's own routing find its endpoint and rate limiting policy.
                signIn.Use((context, nextMiddleware) =>
                {
                    context.SetEndpoint(null);
                    return nextMiddleware(context);
                });
                signIn.UseRouting();
                signIn.UseRateLimiter();
                signIn.UseEndpoints(endpoints => endpoints
                    .MapGet("/", () => Results.Ok())
                    .RequireRateLimiting(RateLimitPolicies.SignIn));
            });
        };
    }

    private sealed class CapturingLoggerProvider : ILoggerProvider
    {
        public ConcurrentQueue<(string Category, string Text)> Entries { get; } = new();

        public ILogger CreateLogger(string categoryName) => new CapturingLogger(categoryName, Entries);

        public void Dispose()
        {
        }

        private sealed class CapturingLogger(string category, ConcurrentQueue<(string Category, string Text)> entries) : ILogger
        {
            public IDisposable? BeginScope<TState>(TState state)
                where TState : notnull => null;

            public bool IsEnabled(LogLevel logLevel) => true;

            public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
            {
                var fields = state is IEnumerable<KeyValuePair<string, object?>> pairs
                    ? string.Join(" ", pairs.Select(p => $"{p.Key}={p.Value}"))
                    : string.Empty;
                entries.Enqueue((category, formatter(state, exception) + " " + fields));
            }
        }
    }
}
