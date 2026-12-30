using System.Globalization;
using System.Net;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Exposure;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

/// <summary>
/// Rate limits of the real pipeline with sign-in (TREK-117): the strict limit per address on the
/// sign-in paths, the limit per signed-in subject and client, and IPv6 clients grouped by /64.
/// Requests arrive from loopback with the client address in <c>X-Forwarded-For</c>, as from the tunnel.
/// </summary>
public sealed class RateLimitTests
{
    private const string AppScope = "openid profile offline_access api";
    private const string CliRedirectUri = "http://127.0.0.1:51234/callback";
    private const string ClientA = "203.0.113.7";
    private const string ClientB = "203.0.113.8";

    [Theory]
    [InlineData("GET", "/connect/authorize")]
    [InlineData("POST", "/connect/authorize")]
    [InlineData("POST", "/connect/token")]
    [InlineData("POST", "/connect/revoke")]
    [InlineData("GET", "/signin-google")]
    [InlineData("GET", "/bff/login")]
    [InlineData("GET", "/bff/signin-oidc")]
    [InlineData("GET", "/BFF/Login/")]
    // Other spellings of the same paths that the server also answers.
    [InlineData("POST", "/connect/token/")]
    [InlineData("POST", "/Connect/Token")]
    [InlineData("POST", "/connect/%74oken")]
    [InlineData("POST", "/connect/%2574oken")]
    [InlineData("POST", "/connect/%2574oken/")]
    [InlineData("POST", "/x/%252e%252e/connect/revoke")]
    public async Task Sign_in_paths_have_the_strict_limit_per_address(string method, string path)
    {
        await using var server = new AuthTestServer(settings: Limits(signIn: 2));
        using var client = Client(server);

        var statuses = new List<HttpStatusCode>();
        for (var i = 0; i < 3; i++)
        {
            using var response = await SendAsync(client, method, path, ClientA);
            statuses.Add(response.StatusCode);
        }

        using var otherAddress = await SendAsync(client, method, path, ClientB);
        using var otherPath = await SendAsync(client, "GET", "/health", ClientA);

        Assert.DoesNotContain(HttpStatusCode.TooManyRequests, statuses.Take(2));
        Assert.Equal(HttpStatusCode.TooManyRequests, statuses[2]);
        Assert.NotEqual(HttpStatusCode.TooManyRequests, otherAddress.StatusCode);
        Assert.Equal(HttpStatusCode.OK, otherPath.StatusCode);
    }

    [Fact]
    public async Task Sign_in_paths_share_one_limit()
    {
        await using var server = new AuthTestServer(settings: Limits(signIn: 3));
        using var client = Client(server);

        using var authorize = await SendAsync(client, "GET", "/connect/authorize", ClientA);
        using var token = await SendAsync(client, "POST", "/connect/token", ClientA);
        using var callback = await SendAsync(client, "GET", "/signin-google", ClientA);
        using var revoke = await SendAsync(client, "POST", "/connect/revoke", ClientA);

        Assert.Equal(HttpStatusCode.BadRequest, authorize.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, token.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, callback.StatusCode);
        Assert.Equal(HttpStatusCode.TooManyRequests, revoke.StatusCode);
        Assert.True(revoke.Headers.Contains("Retry-After"));
    }

    [Fact]
    public async Task Shipped_sign_in_limit_lets_two_sign_ins_through()
    {
        var shipped = new RateLimitSettings().SignInPermitsPerIp;
        await using var server = new AuthTestServer(settings: Limits(signIn: shipped));
        using var client = Client(server);

        await SignInAsync(client, "spundee-app", AppRedirectUri, AppScope);
        await SignInAsync(client, "spundee-app", AppRedirectUri, AppScope);
    }

    [Fact]
    public async Task Shipped_sign_in_limit_lets_three_web_sign_ins_through()
    {
        var shipped = new RateLimitSettings().SignInPermitsPerIp;
        await using var server = new AuthTestServer(settings: Limits(signIn: shipped));
        using var client = Client(server);

        for (var i = 0; i < 3; i++)
        {
            await WebSignInFromAsync(client, ClientA);
        }
    }

    [Fact]
    public async Task Token_requests_of_the_server_count_against_the_web_user_they_are_for()
    {
        // One web sign-in: login, authorize, Google callback, authorize, callback, token request.
        await using var server = new AuthTestServer(settings: Limits(signIn: 6));
        using var client = Client(server);

        // Were the token requests counted against the server's own address, or not at all, the
        // last lines would see another result.
        await WebSignInFromAsync(client, ClientA);
        await WebSignInFromAsync(client, ClientB);

        using var usedUp = await SendAsync(client, "GET", "/bff/login", ClientA);
        using var other = await SendAsync(client, "GET", "/bff/login", "203.0.113.9");
        Assert.Equal(HttpStatusCode.TooManyRequests, usedUp.StatusCode);
        Assert.Equal(HttpStatusCode.Redirect, other.StatusCode);
    }

    private static async Task WebSignInFromAsync(HttpClient client, string address)
    {
        var responses = await WebSignInAsync(client, prepare: request =>
        {
            request.Headers.Add(ExposureTests.RemoteIpHeader, "127.0.0.1");
            request.Headers.Add("X-Forwarded-For", address);
            request.Headers.Add("X-Forwarded-Proto", "https");
        });
        Assert.Equal("/", responses[^1].Headers.Location?.OriginalString);
        responses.ForEach(r => r.Dispose());
    }

    [Fact]
    public async Task Signed_in_client_is_limited_across_addresses()
    {
        await using var server = new AuthTestServer(settings: Limits(perClient: 2));
        using var client = Client(server);
        var app = await AccessTokenAsync(client, "spundee-app", AppRedirectUri);
        var cli = await AccessTokenAsync(client, "spundee-cli", CliRedirectUri);

        using var first = await SendAsync(client, "GET", "/api/me", ClientA, app);
        using var second = await SendAsync(client, "GET", "/api/me", ClientB, app);
        using var limited = await SendAsync(client, "GET", "/api/me", "203.0.113.9", app);
        using var otherClient = await SendAsync(client, "GET", "/api/me", ClientA, cli);
        using var anonymous = await SendAsync(client, "GET", "/health", ClientA);

        Assert.Equal(HttpStatusCode.OK, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, second.StatusCode);
        Assert.Equal(HttpStatusCode.TooManyRequests, limited.StatusCode);
        Assert.True(limited.Headers.Contains("Retry-After"));
        Assert.Equal(HttpStatusCode.OK, otherClient.StatusCode);
        Assert.Equal(HttpStatusCode.OK, anonymous.StatusCode);
    }

    [Fact]
    public async Task Requests_with_a_bad_token_do_not_use_up_the_limit_of_a_client()
    {
        await using var server = new AuthTestServer(settings: Limits(perClient: 1));
        using var client = Client(server);
        var app = await AccessTokenAsync(client, "spundee-app", AppRedirectUri);

        for (var i = 0; i < 3; i++)
        {
            using var refused = await SendAsync(client, "GET", "/api/me", ClientB, "not-a-token");
            Assert.Equal(HttpStatusCode.Unauthorized, refused.StatusCode);
        }

        using var me = await SendAsync(client, "GET", "/api/me", ClientA, app);
        Assert.Equal(HttpStatusCode.OK, me.StatusCode);
    }

    [Theory]
    [InlineData("/health", 2, 1000)]
    [InlineData("/connect/authorize", 1000, 2)]
    public async Task Ipv6_clients_are_limited_by_their_64_network(string path, int perIp, int signIn)
    {
        await using var server = new AuthTestServer(settings: Limits(perIp: perIp, signIn: signIn));
        using var client = Client(server);

        using var first = await SendAsync(client, "GET", path, "2001:db8:1:2::1");
        using var second = await SendAsync(client, "GET", path, "2001:db8:1:2:ffff::2");
        using var limited = await SendAsync(client, "GET", path, "2001:db8:1:2:aaaa:bbbb:cccc:dddd");
        using var otherNetwork = await SendAsync(client, "GET", path, "2001:db8:1:3::1");

        Assert.NotEqual(HttpStatusCode.TooManyRequests, first.StatusCode);
        Assert.NotEqual(HttpStatusCode.TooManyRequests, second.StatusCode);
        Assert.Equal(HttpStatusCode.TooManyRequests, limited.StatusCode);
        Assert.NotEqual(HttpStatusCode.TooManyRequests, otherNetwork.StatusCode);
    }

    [Theory]
    [InlineData("203.0.113.7", "203.0.113.7", "203.0.113.7")]
    [InlineData("::ffff:203.0.113.7", "203.0.113.7", "203.0.113.7")]
    [InlineData("2001:db8:1:2:3:4:5:6", "2001:db8:1:2::/64", "2001:db8:1:2:3:4:5:6")]
    [InlineData(null, "unknown", "unknown")]
    public void Limits_use_the_network_and_the_log_the_full_address(string? remoteIp, string network, string logged)
    {
        var context = new DefaultHttpContext();
        context.Connection.RemoteIpAddress = remoteIp is null ? null : IPAddress.Parse(remoteIp);

        Assert.Equal(network, ExposureSetup.ClientNetwork(context));
        Assert.Equal(logged, ExposureSetup.ClientAddress(context));
    }

    private static Dictionary<string, string> Limits(int perIp = 1000, int signIn = 1000, int perClient = 1000) => new()
    {
        // A long window so a test never crosses a window boundary.
        ["Spundee:Exposure:RateLimit:WindowSeconds"] = "3600",
        ["Spundee:Exposure:RateLimit:PermitsPerIp"] = perIp.ToString(CultureInfo.InvariantCulture),
        ["Spundee:Exposure:RateLimit:SignInPermitsPerIp"] = signIn.ToString(CultureInfo.InvariantCulture),
        ["Spundee:Exposure:RateLimit:PermitsPerClient"] = perClient.ToString(CultureInfo.InvariantCulture),
    };

    private static HttpClient Client(AuthTestServer server) => server.Factory
        .WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
            services.AddSingleton<IStartupFilter, ExposureTests.TestConnectionFilter>()))
        .CreateClient(new WebApplicationFactoryClientOptions
        {
            BaseAddress = new Uri(SpundeeServerFactory.Issuer),
            AllowAutoRedirect = false,
            HandleCookies = true,
        });

    private static async Task<string> AccessTokenAsync(HttpClient client, string clientId, string redirectUri) =>
        (await SignInAsync(client, clientId, redirectUri, AppScope)).GetProperty("access_token").GetString()!;

    private static async Task<HttpResponseMessage> SendAsync(
        HttpClient client,
        string method,
        string path,
        string forwardedFor,
        string? accessToken = null)
    {
        using var request = new HttpRequestMessage(new HttpMethod(method), path);
        request.Headers.Add(ExposureTests.RemoteIpHeader, "127.0.0.1");
        request.Headers.Add("X-Forwarded-For", forwardedFor);
        request.Headers.Add("X-Forwarded-Proto", "https");
        if (method == "POST")
        {
            request.Content = new FormUrlEncodedContent([]);
        }

        if (accessToken is not null)
        {
            request.Headers.Authorization = new("Bearer", accessToken);
        }

        return await client.SendAsync(request, TestContext.Current.CancellationToken);
    }
}
