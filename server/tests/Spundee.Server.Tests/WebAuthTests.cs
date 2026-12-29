using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using OpenIddict.Abstractions;
using OpenIddict.Validation.AspNetCore;
using Spundee.Server.Auth;
using Spundee.Server.Data;
using Spundee.Server.Web;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

/// <summary>
/// The web frontend's sign-in (TREK-106): the cookie session, the CSRF header, what the browser
/// gets to see, and how a session ends.
/// </summary>
public sealed class WebAuthTests
{
    private const string PartnerSubject = "100000000000000000002";
    private static readonly string[] TokenNames = ["access_token", "refresh_token", "id_token"];

    [Fact]
    public async Task Sign_in_gives_a_session_for_the_api_and_the_user_endpoint()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        await SignInAsync(browser);

        using var me = await WebRequestAsync(browser, "/api/me");
        using var user = await WebRequestAsync(browser, "/bff/user");
        Assert.Equal(HttpStatusCode.OK, me.StatusCode);
        Assert.Equal(HttpStatusCode.OK, user.StatusCode);
        var body = await ReadJsonAsync<JsonElement>(user);
        Assert.Equal("Test Owner", body.GetProperty("name").GetString());
        Assert.Equal("owner@example.com", body.GetProperty("email").GetString());
        Assert.True(body.GetProperty("isOwner").GetBoolean());
        Assert.Equal("no-store", me.Headers.CacheControl?.ToString());
    }

    [Fact]
    public async Task Session_cookie_has_the_strict_attributes()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        var responses = await WebSignInAsync(browser);

        var cookie = Assert.Single(
            responses[^1].Headers.GetValues("Set-Cookie"),
            c => c.StartsWith(WebAuthSetup.SessionCookieName + "=", StringComparison.Ordinal));
        var attributes = cookie.Split(';', StringSplitOptions.TrimEntries).Skip(1).ToList();
        Assert.StartsWith("__Host-", cookie, StringComparison.Ordinal);
        Assert.Equal(["path=/", "secure", "samesite=strict", "httponly"], attributes);
    }

    [Fact]
    public async Task No_token_reaches_the_browser()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        var responses = await WebSignInAsync(browser);
        responses.Add(await WebRequestAsync(browser, "/bff/user"));
        responses.Add(await WebRequestAsync(browser, "/api/me"));
        server.Clock.Offset = TimeSpan.FromMinutes(20);
        responses.Add(await WebRequestAsync(browser, "/bff/user"));
        var before = await SessionTokensAsync(server, responses);
        responses.Add(await WebRequestAsync(browser, "/bff/logout", HttpMethod.Post));

        // The tokens as the server holds them are the strings to look for.
        Assert.Equal(3, before.Count);
        foreach (var response in responses)
        {
            var text = response.Headers + await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
            Assert.All(before, token => Assert.DoesNotContain(token, text, StringComparison.Ordinal));
            Assert.DoesNotContain("_token", text, StringComparison.Ordinal);
            // Every JWT, encrypted or not, starts with this.
            Assert.DoesNotContain("eyJ", text, StringComparison.Ordinal);
        }
    }

    [Theory]
    [InlineData("GET", "/api/me")]
    [InlineData("GET", "/api/unknown")]
    [InlineData("GET", "/bff/user")]
    [InlineData("POST", "/bff/logout")]
    public async Task Without_a_session_the_answer_is_401_and_never_a_redirect(string method, string path)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var anonymous = await WebRequestAsync(browser, path, new HttpMethod(method));
        browser.DefaultRequestHeaders.Add("Cookie", WebAuthSetup.SessionCookieName + "=made-up");
        using var badCookie = await WebRequestAsync(browser, path, new HttpMethod(method));

        Assert.Equal(HttpStatusCode.Unauthorized, anonymous.StatusCode);
        Assert.Null(anonymous.Headers.Location);
        Assert.Equal(HttpStatusCode.Unauthorized, badCookie.StatusCode);
        Assert.Null(badCookie.Headers.Location);
    }

    [Theory]
    [InlineData("GET", "/api/me")]
    [InlineData("GET", "/bff/user")]
    [InlineData("POST", "/bff/logout")]
    public async Task Cookie_without_the_csrf_header_is_refused(string method, string path)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        using var refused = await WebRequestAsync(browser, path, new HttpMethod(method), csrf: false);
        using var stillSignedIn = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal(HttpStatusCode.Unauthorized, refused.StatusCode);
        Assert.Equal(HttpStatusCode.OK, stillSignedIn.StatusCode);
    }

    [Fact]
    public async Task Bearer_token_needs_no_csrf_header_and_wins_over_the_cookie()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);
        var tokens = await AuthTestServer.SignInAsync(browser, "spundee-app", AppRedirectUri, "openid api");

        using var good = await GetMeAsync(browser, tokens.GetProperty("access_token").GetString());
        using var bad = await GetMeAsync(browser, "not-a-token");

        Assert.Equal(HttpStatusCode.OK, good.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, bad.StatusCode);
    }

    [Fact]
    public async Task Logout_is_a_post_that_ends_the_session_and_revokes_the_refresh_token()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var responses = await WebSignInAsync(browser);
        var cookie = SessionCookie(responses[^1]);

        using var get = await WebRequestAsync(browser, "/bff/logout");
        using var stillSignedIn = await WebRequestAsync(browser, "/bff/user");
        using var logout = await WebRequestAsync(browser, "/bff/logout", HttpMethod.Post);
        using var after = await WebRequestAsync(browser, "/bff/user");
        // A copy of the cookie is worthless too.
        using var thief = server.CreateBrowser();
        thief.DefaultRequestHeaders.Add("Cookie", cookie);
        using var stolen = await WebRequestAsync(thief, "/bff/user");

        Assert.NotEqual(HttpStatusCode.NoContent, get.StatusCode);
        Assert.Equal(HttpStatusCode.OK, stillSignedIn.StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, logout.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, after.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, stolen.StatusCode);
        Assert.Equal(["revoked"], await RefreshTokenStatusesAsync(server));
    }

    [Theory]
    [InlineData("/trades?year=2030&side=BUY", "/trades?year=2030&side=BUY")]
    [InlineData("/obchody?hledat=Škoda €", "/obchody?hledat=%C5%A0koda %E2%82%AC")]
    [InlineData("https://evil.example/", "/")]
    [InlineData("//evil.example/", "/")]
    [InlineData("/\\evil.example/", "/")]
    [InlineData("/\t/evil.example/", "/")]
    [InlineData("\\/evil.example/", "/")]
    [InlineData("javascript:alert(1)", "/")]
    [InlineData("evil.example", "/")]
    [InlineData("", "/")]
    public async Task Login_returns_only_to_this_site(string returnUrl, string expected)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        var responses = await WebSignInAsync(browser, returnUrl);

        Assert.Equal(expected, responses[^1].Headers.Location?.OriginalString);
    }

    [Fact]
    public async Task Account_outside_the_allow_list_gets_no_session()
    {
        await using var server = new AuthTestServer();
        server.Google.Subject = "999";
        using var browser = server.CreateBrowser();

        var responses = await WebSignInAsync(browser);
        using var user = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal("/?signin=denied", responses[^1].Headers.Location?.OriginalString);
        Assert.Equal(HttpStatusCode.Unauthorized, user.StatusCode);
    }

    [Fact]
    public async Task Forged_callback_goes_back_to_the_frontend_without_a_session()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var response = await browser.GetAsync(
            "/bff/signin-oidc?code=x&state=y", TestContext.Current.CancellationToken);

        Assert.Equal("/?signin=failed", response.Headers.Location?.OriginalString);
        Assert.False(response.Headers.TryGetValues("Set-Cookie", out var cookies)
            && cookies.Any(c => c.StartsWith(WebAuthSetup.SessionCookieName, StringComparison.Ordinal)));
    }

    [Fact]
    public async Task Partner_is_signed_in_but_is_not_the_owner()
    {
        await using var server = new AuthTestServer(allowedSubjects: [OwnerSubject, PartnerSubject]);
        server.Google.Subject = PartnerSubject;
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        using var user = await WebRequestAsync(browser, "/bff/user");

        Assert.False((await ReadJsonAsync<JsonElement>(user)).GetProperty("isOwner").GetBoolean());
    }

    [Theory]
    [InlineData(OwnerSubject, OwnerSubject, HttpStatusCode.OK)]
    [InlineData(PartnerSubject, OwnerSubject, HttpStatusCode.Forbidden)]
    // No owner configured, or one that is not on the allow-list: nobody is the owner.
    [InlineData(OwnerSubject, "", HttpStatusCode.Forbidden)]
    [InlineData(OwnerSubject, "999", HttpStatusCode.Forbidden)]
    public async Task Owner_policy_admits_only_the_owner(string subject, string owner, HttpStatusCode expected)
    {
        await using var server = new AuthTestServer(
            allowedSubjects: [OwnerSubject, PartnerSubject],
            settings: new Dictionary<string, string> { ["Spundee:Auth:OwnerGoogleSubject"] = owner });
        server.Google.Subject = subject;
        using var browser = CreateBrowserWithProbes(server);
        await SignInAsync(browser);
        var tokens = await AuthTestServer.SignInAsync(browser, "spundee-app", AppRedirectUri, "openid api");
        using var bearerRequest = new HttpRequestMessage(HttpMethod.Get, ExposureTests.TestConnectionFilter.OwnerProbePath);
        bearerRequest.Headers.Authorization = new("Bearer", tokens.GetProperty("access_token").GetString());

        using var session = await WebRequestAsync(browser, ExposureTests.TestConnectionFilter.OwnerProbePath);
        using var noCsrf = await WebRequestAsync(browser, ExposureTests.TestConnectionFilter.OwnerProbePath, csrf: false);
        using var bearer = await browser.SendAsync(bearerRequest, TestContext.Current.CancellationToken);

        Assert.Equal(expected, session.StatusCode);
        Assert.Equal(expected, bearer.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, noCsrf.StatusCode);
    }

    [Fact]
    public async Task Web_session_never_opens_mcp()
    {
        await using var server = new AuthTestServer();
        using var browser = CreateBrowserWithProbes(server);
        await SignInAsync(browser);
        var mcp = await AuthTestServer.SignInAsync(browser, "claude-code", "http://127.0.0.1:51234/callback", "mcp");
        using var bearerRequest = new HttpRequestMessage(HttpMethod.Get, ExposureTests.TestConnectionFilter.McpProbePath);
        bearerRequest.Headers.Authorization = new("Bearer", mcp.GetProperty("access_token").GetString());

        using var session = await WebRequestAsync(browser, ExposureTests.TestConnectionFilter.McpProbePath);
        using var bearer = await browser.SendAsync(bearerRequest, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.Unauthorized, session.StatusCode);
        Assert.Equal(HttpStatusCode.OK, bearer.StatusCode);

        // The audience check alone would refuse today's sessions too. The cookie must not even be
        // read here, whatever a session holds later.
        var policy = await server.Factory.Services.GetRequiredService<IAuthorizationPolicyProvider>()
            .GetPolicyAsync(OAuthServerInfo.McpPolicy);
        Assert.Equal([OpenIddictValidationAspNetCoreDefaults.AuthenticationScheme], policy!.AuthenticationSchemes);
    }

    [Fact]
    public async Task New_sign_in_ends_the_old_session_and_gets_a_new_key()
    {
        await using var server = new AuthTestServer(allowedSubjects: [OwnerSubject, PartnerSubject]);
        server.Google.Subject = PartnerSubject;
        // This client sends the cookie on every request, as a browser without SameSite would.
        using var browser = server.CreateBrowser();
        var oldCookie = SessionCookie((await WebSignInAsync(browser))[^1]);

        server.Google.Subject = OwnerSubject;
        await SignInAsync(browser);

        using var oldCopy = server.CreateBrowser();
        oldCopy.DefaultRequestHeaders.Add("Cookie", oldCookie);
        using var old = await WebRequestAsync(oldCopy, "/bff/user");
        using var current = await WebRequestAsync(browser, "/bff/user");
        Assert.Equal(HttpStatusCode.Unauthorized, old.StatusCode);
        Assert.Equal(HttpStatusCode.OK, current.StatusCode);
        Assert.True((await ReadJsonAsync<JsonElement>(current)).GetProperty("isOwner").GetBoolean());
    }

    [Fact]
    public async Task Request_without_the_csrf_header_does_not_keep_a_session_alive()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        server.Clock.Offset = TimeSpan.FromHours(11);
        using var refused = await WebRequestAsync(browser, "/bff/user", csrf: false);
        server.Clock.Offset = TimeSpan.FromHours(13);
        using var idle = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal(HttpStatusCode.Unauthorized, refused.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, idle.StatusCode);
    }

    [Fact]
    public async Task Parallel_requests_refresh_expired_tokens_once()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        // Twice, each time past the access token and the reuse leeway of the refresh token.
        for (var round = 1; round <= 2; round++)
        {
            server.Clock.Offset += TimeSpan.FromMinutes(20);
            var responses = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => WebRequestAsync(browser, "/bff/user")));

            Assert.All(responses, r => Assert.Equal(HttpStatusCode.OK, r.StatusCode));
            Assert.Equal(round, (await RefreshTokenStatusesAsync(server)).Count(s => s == "redeemed"));
        }
    }

    [Fact]
    public async Task Session_ends_at_the_next_refresh_when_its_sign_in_is_revoked()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);
        await using (var scope = server.Factory.Services.CreateAsyncScope())
        {
            // What restoring a backup does (TREK-120).
            var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
            await db.Database.ExecuteSqlRawAsync(
                "UPDATE OpenIddictTokens SET Status = 'revoked'", TestContext.Current.CancellationToken);
        }

        server.Clock.Offset = TimeSpan.FromMinutes(20);
        using var refused = await WebRequestAsync(browser, "/api/me");
        using var stillRefused = await WebRequestAsync(browser, "/api/me");

        Assert.Equal(HttpStatusCode.Unauthorized, refused.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, stillRefused.StatusCode);
    }

    [Fact]
    public async Task Idle_session_ends()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        server.Clock.Offset = TimeSpan.FromHours(11);
        using var used = await WebRequestAsync(browser, "/bff/user");
        server.Clock.Offset += TimeSpan.FromHours(11);
        using var usedAgain = await WebRequestAsync(browser, "/bff/user");
        server.Clock.Offset += TimeSpan.FromHours(13);
        using var idle = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal(HttpStatusCode.OK, used.StatusCode);
        Assert.Equal(HttpStatusCode.OK, usedAgain.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, idle.StatusCode);
    }

    [Fact]
    public async Task Session_ends_at_its_maximum_lifetime_even_when_used()
    {
        await using var server = new AuthTestServer(settings: new Dictionary<string, string>
        {
            ["Spundee:Web:MaxLifetime"] = "20:00:00",
        });
        using var browser = server.CreateBrowser();
        await SignInAsync(browser);

        server.Clock.Offset = TimeSpan.FromHours(10);
        using var used = await WebRequestAsync(browser, "/bff/user");
        server.Clock.Offset = TimeSpan.FromHours(20.5);
        using var ended = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal(HttpStatusCode.OK, used.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, ended.StatusCode);
    }

    [Fact]
    public async Task Sign_in_works_over_a_real_loopback_connection_as_behind_the_tunnel()
    {
        await using var server = new AuthTestServer("Production");
        server.Factory.UseKestrel(0);
        server.Factory.StartServer();
        using var handler = new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false };
        using var browser = new HttpClient(new CookieJar(handler)) { BaseAddress = server.Factory.ClientOptions.BaseAddress };

        var responses = await WebSignInAsync(browser);
        using var user = await WebRequestAsync(browser, "/bff/user");

        Assert.Equal("/", responses[^1].Headers.Location?.OriginalString);
        Assert.Equal(HttpStatusCode.OK, user.StatusCode);
    }

    [Theory]
    [InlineData("http://localhost:5080", "http://localhost:5080/")]
    [InlineData("http://127.0.0.1:5080", "http://127.0.0.1:5080/")]
    [InlineData("http://[::1]:5080", "http://[::1]:5080/")]
    [InlineData("http://+:8080", "http://localhost:8080/")]
    [InlineData("http://[::]:8080", "http://127.0.0.1:8080/")]
    [InlineData("http://0.0.0.0:8080", "http://127.0.0.1:8080/")]
    public void Own_requests_go_to_the_loopback_address(string listening, string expected) =>
        Assert.Equal(expected, OwnServerTransport.LoopbackAddress(["https://localhost:1", listening]).AbsoluteUri);

    private static HttpClient CreateBrowserWithProbes(AuthTestServer server) => server.Factory
        .WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
            services.AddSingleton<IStartupFilter, ExposureTests.TestConnectionFilter>()))
        .CreateClient(new WebApplicationFactoryClientOptions
        {
            BaseAddress = new Uri(SpundeeServerFactory.Issuer),
            AllowAutoRedirect = false,
        });

    private static async Task SignInAsync(HttpClient browser)
    {
        var responses = await WebSignInAsync(browser);
        Assert.Equal("/", responses[^1].Headers.Location?.OriginalString);
        responses.ForEach(r => r.Dispose());
    }

    private static string SessionCookie(HttpResponseMessage response) => response.Headers.GetValues("Set-Cookie")
        .Single(c => c.StartsWith(WebAuthSetup.SessionCookieName + "=", StringComparison.Ordinal))
        .Split(';')[0];

    // The tokens in the server's session: read through the session store with the key the cookie protects.
    private static async Task<List<string>> SessionTokensAsync(AuthTestServer server, List<HttpResponseMessage> responses)
    {
        var services = server.Factory.Services;
        var format = services
            .GetRequiredService<Microsoft.Extensions.Options.IOptionsMonitor<Microsoft.AspNetCore.Authentication.Cookies.CookieAuthenticationOptions>>()
            .Get(WebAuthSetup.SessionScheme).TicketDataFormat;
        var cookie = responses.Where(r => r.Headers.Contains("Set-Cookie"))
            .SelectMany(r => r.Headers.GetValues("Set-Cookie"))
            .Last(c => c.StartsWith(WebAuthSetup.SessionCookieName + "=", StringComparison.Ordinal))
            .Split(';')[0].Split('=', 2)[1];
        var key = format.Unprotect(cookie)!.Principal.Claims.Single().Value;
        var ticket = await services.GetRequiredService<WebSessionStore>().RetrieveAsync(key);
        return TokenNames
            .Select(name => Microsoft.AspNetCore.Authentication.AuthenticationTokenExtensions.GetTokenValue(ticket!.Properties, name))
            .OfType<string>()
            .ToList();
    }

    private static async Task<List<string?>> RefreshTokenStatusesAsync(AuthTestServer server)
    {
        await using var scope = server.Factory.Services.CreateAsyncScope();
        var manager = scope.ServiceProvider.GetRequiredService<IOpenIddictTokenManager>();
        var statuses = new List<string?>();
        await foreach (var token in manager.ListAsync(cancellationToken: TestContext.Current.CancellationToken))
        {
            if (await manager.GetTypeAsync(token, TestContext.Current.CancellationToken) is "refresh_token" or "urn:ietf:params:oauth:token-type:refresh_token")
            {
                statuses.Add(await manager.GetStatusAsync(token, TestContext.Current.CancellationToken));
            }
        }

        return statuses;
    }

    /// <summary>
    /// The browser behind a tunnel: the tunnel's headers on plain HTTP, and the cookies, which a
    /// cookie container would not send because they are <c>Secure</c>.
    /// </summary>
    private sealed class CookieJar(HttpMessageHandler inner) : DelegatingHandler(inner)
    {
        private readonly Dictionary<string, string> cookies = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            // The issuer's address is the public name; the connection goes to the loopback port.
            var path = request.RequestUri!.PathAndQuery;
            request.RequestUri = new Uri(request.RequestUri.IsDefaultPort ? BaseAddress! : request.RequestUri, path);
            BaseAddress ??= request.RequestUri;
            request.Headers.Host = "localhost";
            request.Headers.Add("X-Forwarded-For", "203.0.113.7");
            request.Headers.Add("X-Forwarded-Proto", "https");
            if (cookies.Count > 0)
            {
                request.Headers.Add("Cookie", string.Join("; ", cookies.Select(c => $"{c.Key}={c.Value}")));
            }

            var response = await base.SendAsync(request, cancellationToken);
            foreach (var cookie in response.Headers.TryGetValues("Set-Cookie", out var values) ? values : [])
            {
                var pair = cookie.Split(';')[0].Split('=', 2);
                cookies[pair[0]] = pair[1];
            }

            return response;
        }

        private Uri? BaseAddress { get; set; }
    }
}
