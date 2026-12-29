using System.Net;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authentication.Google;
using Microsoft.AspNetCore.Authentication.OpenIdConnect;
using Microsoft.AspNetCore.WebUtilities;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.IdentityModel.Tokens;
using OpenIddict.Server;
using Spundee.Server.Web;

namespace Spundee.Server.Tests;

/// <summary>
/// The server with sign-in configured against <see cref="FakeGoogle"/>: a Google client id, a
/// fake client secret, the allow-list from <paramref name="allowedSubjects"/> (the owner by
/// default), and a clock the tests can move forward.
/// </summary>
public sealed class AuthTestServer : IAsyncDisposable
{
    public const string OwnerSubject = "100000000000000000001";
    public const string GoogleClientId = "test-client.apps.googleusercontent.com";
    public const string AppRedirectUri = "http://127.0.0.1:51234/oauth2redirect";

    public FakeGoogle Google { get; } = new();

    /// <summary>The OAuth server's clock: real time plus <see cref="ShiftableClock.Offset"/>.</summary>
    public ShiftableClock Clock { get; } = new();

    public SpundeeServerFactory Factory { get; }

    public AuthTestServer(
        string environment = "Development",
        string? dataDirectory = null,
        bool keepData = false,
        IReadOnlyList<string>? allowedSubjects = null,
        bool fakeGoogleSecret = true,
        IReadOnlyDictionary<string, string>? settings = null)
    {
        Factory = CreateFactory(environment, dataDirectory, keepData, allowedSubjects, fakeGoogleSecret, settings);
    }

    private SpundeeServerFactory CreateFactory(
        string environment,
        string? dataDirectory,
        bool keepData,
        IReadOnlyList<string>? allowedSubjects,
        bool fakeGoogleSecret,
        IReadOnlyDictionary<string, string>? extra)
    {
        var all = new Dictionary<string, string>
        {
            ["Spundee:Auth:GoogleClientId"] = GoogleClientId,
            // Every test request comes from one address; RateLimitTests set their own limits.
            ["Spundee:Exposure:RateLimit:SignInPermitsPerIp"] = "1000",
        };
        var subjects = allowedSubjects ?? [OwnerSubject];
        all["Spundee:Auth:OwnerGoogleSubject"] = OwnerSubject;
        for (var i = 0; i < subjects.Count; i++)
        {
            all[$"Spundee:Auth:AllowedGoogleSubjects:{i}"] = subjects[i];
        }

        foreach (var (key, value) in extra ?? new Dictionary<string, string>())
        {
            all[key] = value;
        }

        return new SpundeeServerFactory(
            environment,
            dataDirectory,
            keepData,
            settings: all,
            services: services =>
            {
                services.PostConfigure<GoogleOptions>(GoogleDefaults.AuthenticationScheme, options =>
                {
                    if (fakeGoogleSecret)
                    {
                        options.ClientSecret = "test-google-secret";
                    }

                    options.Backchannel = new HttpClient(Google);
                });
                // The production reuse leeway stays; tests move the server's clock past it.
                services.PostConfigure<OpenIddictServerOptions>(options => options.TimeProvider = Clock);
                // Web sessions follow the same clock.
                services.PostConfigure<CookieAuthenticationOptions>(
                    WebAuthSetup.SessionScheme, options => options.TimeProvider = Clock);
                services.PostConfigure<OpenIdConnectOptions>(
                    WebAuthSetup.OidcScheme, options => options.TimeProvider = Clock);
                services.AddSingleton(sp => new WebSessionStore(sp.GetRequiredService<WebSettings>(), Clock));
            });
    }

    public HttpClient CreateBrowser() => Factory.CreateBrowser();

    public ValueTask DisposeAsync() => Factory.DisposeAsync();

    /// <summary>A PKCE verifier and its S256 challenge.</summary>
    public static (string Verifier, string Challenge) NewPkce()
    {
        var verifier = Base64UrlEncoder.Encode(RandomNumberGenerator.GetBytes(32));
        var challenge = Base64UrlEncoder.Encode(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        return (verifier, challenge);
    }

    /// <summary>
    /// Runs an authorization request like a browser: to Google (the fake), back to the callback,
    /// back to the authorization endpoint. Returns the last response, normally the redirect to the client.
    /// </summary>
    public static async Task<HttpResponseMessage> AuthorizeAsync(HttpClient browser, IDictionary<string, string?> parameters)
    {
        var ct = TestContext.Current.CancellationToken;
        var first = await browser.GetAsync(QueryHelpers.AddQueryString("/connect/authorize", parameters), ct);
        if (first.StatusCode != HttpStatusCode.Redirect || first.Headers.Location?.Host != "accounts.google.com")
        {
            return first;
        }

        var google = QueryHelpers.ParseQuery(first.Headers.Location.Query);
        Assert.Equal(GoogleClientId, google["client_id"].ToString());
        Assert.Equal($"{SpundeeServerFactory.Issuer}/signin-google", google["redirect_uri"].ToString());

        using var callback = await browser.GetAsync(
            QueryHelpers.AddQueryString("/signin-google", new Dictionary<string, string?>
            {
                ["code"] = "google-code",
                ["state"] = google["state"].ToString(),
            }),
            ct);
        Assert.Equal(HttpStatusCode.Redirect, callback.StatusCode);
        Assert.StartsWith("/connect/authorize?", callback.Headers.Location!.OriginalString, StringComparison.Ordinal);

        return await browser.GetAsync(callback.Headers.Location, ct);
    }

    /// <summary>The usual authorization request of a client, with PKCE S256.</summary>
    public static Dictionary<string, string?> AuthorizationRequest(
        string clientId,
        string redirectUri,
        string scope,
        string challenge,
        string? resource = null)
    {
        var parameters = new Dictionary<string, string?>
        {
            ["client_id"] = clientId,
            ["redirect_uri"] = redirectUri,
            ["response_type"] = "code",
            ["scope"] = scope,
            ["state"] = "client-state",
            ["code_challenge"] = challenge,
            ["code_challenge_method"] = "S256",
        };
        if (resource is not null)
        {
            parameters["resource"] = resource;
        }

        return parameters;
    }

    /// <summary>The query of a redirect to the client (code or error).</summary>
    public static Dictionary<string, string> RedirectQuery(HttpResponseMessage response, string redirectUri)
    {
        Assert.True(
            response.StatusCode == HttpStatusCode.Redirect,
            $"{response.StatusCode}: {response.Content.ReadAsStringAsync().GetAwaiter().GetResult()}");
        var location = response.Headers.Location!;
        Assert.StartsWith(redirectUri + "?", location.AbsoluteUri, StringComparison.Ordinal);
        return QueryHelpers.ParseQuery(location.Query).ToDictionary(p => p.Key, p => p.Value.ToString());
    }

    /// <summary>
    /// The OAuth error of a refused authorization request: from the redirect to the client, or,
    /// when OpenIddict answers itself (a request it rejects before the server's own code), from
    /// its plain text error page.
    /// </summary>
    public static async Task<string?> AuthorizationErrorAsync(HttpResponseMessage response, string redirectUri)
    {
        if (response.StatusCode == HttpStatusCode.Redirect)
        {
            return RedirectQuery(response, redirectUri).GetValueOrDefault("error");
        }

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        var text = await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
        return text.Split('\n').Select(l => l.Trim()).FirstOrDefault(l => l.StartsWith("error:", StringComparison.Ordinal))?["error:".Length..];
    }

    public static async Task<(HttpStatusCode Status, JsonElement Body)> PostTokenAsync(
        HttpClient client,
        IDictionary<string, string> form,
        string path = "/connect/token")
    {
        using var content = new FormUrlEncodedContent(form);
        using var response = await client.PostAsync(path, content, TestContext.Current.CancellationToken);
        var text = await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
        var body = string.IsNullOrEmpty(text) ? default : JsonSerializer.Deserialize<JsonElement>(text);
        return (response.StatusCode, body);
    }

    /// <summary>Signs the fake Google user in with a client and exchanges the code for tokens.</summary>
    public static async Task<JsonElement> SignInAsync(
        HttpClient browser,
        string clientId,
        string redirectUri,
        string scope,
        string? resource = null,
        string? clientSecret = null)
    {
        var (verifier, challenge) = NewPkce();
        using var response = await AuthorizeAsync(browser, AuthorizationRequest(clientId, redirectUri, scope, challenge, resource));
        var query = RedirectQuery(response, redirectUri);
        Assert.True(query.ContainsKey("code"), $"No code: {string.Join(", ", query)}");
        Assert.Equal("client-state", query["state"]);

        var form = new Dictionary<string, string>
        {
            ["grant_type"] = "authorization_code",
            ["client_id"] = clientId,
            ["code"] = query["code"],
            ["redirect_uri"] = redirectUri,
            ["code_verifier"] = verifier,
        };
        if (clientSecret is not null)
        {
            form["client_secret"] = clientSecret;
        }

        var (status, body) = await PostTokenAsync(browser, form);
        Assert.True(status == HttpStatusCode.OK, $"Token request failed: {status} {body}");
        return body;
    }

    public static async Task<(HttpStatusCode Status, JsonElement Body)> RefreshAsync(
        HttpClient client,
        string clientId,
        string refreshToken) =>
        await PostTokenAsync(client, new Dictionary<string, string>
        {
            ["grant_type"] = "refresh_token",
            ["client_id"] = clientId,
            ["refresh_token"] = refreshToken,
        });

    /// <summary>
    /// Signs the fake Google user in through the web frontend's login, following the redirects
    /// like a browser. Returns every response on the way; the last one is the redirect to the page.
    /// </summary>
    public static async Task<List<HttpResponseMessage>> WebSignInAsync(
        HttpClient browser, string returnUrl = "/", Action<HttpRequestMessage>? prepare = null)
    {
        var responses = new List<HttpResponseMessage>();
        var next = QueryHelpers.AddQueryString("/bff/login", "returnUrl", returnUrl);
        while (true)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, next);
            prepare?.Invoke(request);
            var response = await browser.SendAsync(request, TestContext.Current.CancellationToken);
            responses.Add(response);
            if (response.Headers.Location is not { } location)
            {
                return responses;
            }

            if (location is { IsAbsoluteUri: true, Host: "accounts.google.com" })
            {
                next = QueryHelpers.AddQueryString("/signin-google", new Dictionary<string, string?>
                {
                    ["code"] = "google-code",
                    ["state"] = QueryHelpers.ParseQuery(location.Query)["state"].ToString(),
                });
                continue;
            }

            next = location.OriginalString;
            if (request.RequestUri!.AbsolutePath == WebAuthSetup.CallbackPath)
            {
                return responses;
            }
        }
    }

    /// <summary>A request as the frontend sends it: the cookies of the browser and the CSRF header.</summary>
    public static async Task<HttpResponseMessage> WebRequestAsync(
        HttpClient browser, string path, HttpMethod? method = null, bool csrf = true)
    {
        using var request = new HttpRequestMessage(method ?? HttpMethod.Get, path);
        if (csrf)
        {
            request.Headers.Add(WebAuthSetup.CsrfHeader, "1");
        }

        return await browser.SendAsync(request, TestContext.Current.CancellationToken);
    }

    public static async Task<HttpResponseMessage> GetMeAsync(HttpClient client, string? accessToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, "/api/me");
        if (accessToken is not null)
        {
            request.Headers.Authorization = new("Bearer", accessToken);
        }

        return await client.SendAsync(request, TestContext.Current.CancellationToken);
    }

    public static async Task<T?> ReadJsonAsync<T>(HttpResponseMessage response) =>
        await response.Content.ReadFromJsonAsync<T>(TestContext.Current.CancellationToken);
}

/// <summary>System time moved forward by <see cref="Offset"/>.</summary>
public sealed class ShiftableClock : TimeProvider
{
    public TimeSpan Offset { get; set; }

    public override DateTimeOffset GetUtcNow() => System.GetUtcNow() + Offset;
}
