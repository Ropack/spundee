using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Authentication.Google;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Spundee.Server.Backups;
using Spundee.Server.Data;
using Spundee.Server.Features.Account;
using Spundee.Server.Secrets;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

public sealed class AuthTests
{
    private const string AppScope = "openid profile offline_access api";
    private const string McpResource = SpundeeServerFactory.Issuer + "/mcp";
    private const string ClaudeAiRedirect = "https://claude.ai/api/mcp/auth_callback";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Discovery_offers_code_flow_with_pkce_s256_only_at_both_metadata_paths()
    {
        await using var server = new AuthTestServer();
        using var client = server.CreateBrowser();

        foreach (var path in new[] { "/.well-known/openid-configuration", "/.well-known/oauth-authorization-server" })
        {
            var document = await GetJsonAsync(client, path);

            Assert.Equal(SpundeeServerFactory.Issuer + "/", document.GetProperty("issuer").GetString());
            Assert.Equal(SpundeeServerFactory.Issuer + "/connect/authorize", document.GetProperty("authorization_endpoint").GetString());
            Assert.Equal(SpundeeServerFactory.Issuer + "/connect/token", document.GetProperty("token_endpoint").GetString());
            Assert.Equal(SpundeeServerFactory.Issuer + "/connect/revoke", document.GetProperty("revocation_endpoint").GetString());
            Assert.Equal(["S256"], Strings(document.GetProperty("code_challenge_methods_supported")));
            Assert.Equal(["code"], Strings(document.GetProperty("response_types_supported")));
            Assert.Equal(
                ["authorization_code", "refresh_token"],
                Strings(document.GetProperty("grant_types_supported")).Order());
            Assert.Contains("none", Strings(document.GetProperty("token_endpoint_auth_methods_supported")));
            // Claude asks for a refresh token only when this is listed.
            Assert.Contains("offline_access", Strings(document.GetProperty("scopes_supported")));
            // No dynamic client registration (ADR-0021).
            Assert.False(document.TryGetProperty("registration_endpoint", out _));
        }
    }

    [Fact]
    public async Task Mcp_protected_resource_metadata_names_the_mcp_url_and_this_issuer()
    {
        await using var server = new AuthTestServer();
        using var client = server.CreateBrowser();

        var metadata = await GetJsonAsync(client, "/.well-known/oauth-protected-resource/mcp");
        var issuer = (await GetJsonAsync(client, "/.well-known/oauth-authorization-server")).GetProperty("issuer").GetString()!;

        Assert.Equal(McpResource, metadata.GetProperty("resource").GetString());
        Assert.Equal([issuer], Strings(metadata.GetProperty("authorization_servers")));
        Assert.Equal(["mcp"], Strings(metadata.GetProperty("scopes_supported")));
        Assert.Equal(["header"], Strings(metadata.GetProperty("bearer_methods_supported")));
    }

    [Fact]
    public async Task Allowed_account_signs_in_with_the_app_and_calls_the_api()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        // Any port on the loopback redirect (RFC 8252), as the Windows app and the CLI need.
        var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);

        Assert.True(tokens.TryGetProperty("refresh_token", out _));
        Assert.True(tokens.TryGetProperty("id_token", out _));
        Assert.InRange(tokens.GetProperty("expires_in").GetInt32(), 60, 15 * 60);
        using var me = await GetMeAsync(browser, tokens.GetProperty("access_token").GetString());
        Assert.Equal(HttpStatusCode.OK, me.StatusCode);
        var user = await ReadJsonAsync<CurrentUser>(me);
        Assert.Equal("Test Owner", user!.Name);
        Assert.Equal("owner@example.com", user.Email);
        Assert.Contains(server.Google.Requests, r => r.StartsWith("POST https://oauth2.googleapis.com/token", StringComparison.Ordinal));

        // The external Google cookie is used once: a second sign-in goes through Google again.
        var before = server.Google.Requests.Count;
        await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);
        Assert.True(server.Google.Requests.Count > before);

        await using var scope = server.Factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        var row = await db.Users.SingleAsync(Ct);
        Assert.Equal(OwnerSubject, row.GoogleSubject);
        Assert.Equal(user.Id, row.Id);
    }

    [Theory]
    [InlineData("100000000000000000002", true)]
    [InlineData(OwnerSubject, false)]
    public async Task Account_off_the_allow_list_or_with_an_unverified_email_is_refused(string subject, bool emailVerified)
    {
        await using var server = new AuthTestServer();
        server.Google.Subject = subject;
        server.Google.EmailVerified = emailVerified;
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(browser, AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, challenge));

        var query = RedirectQuery(response, AppRedirectUri);
        Assert.Equal("access_denied", query["error"]);
        Assert.False(query.ContainsKey("code"));
        await using var scope = server.Factory.Services.CreateAsyncScope();
        Assert.Empty(scope.ServiceProvider.GetRequiredService<SpundeeDbContext>().Users);
    }

    [Fact]
    public async Task Same_email_on_another_google_subject_is_refused()
    {
        await using var server = new AuthTestServer();
        server.Google.Subject = "100000000000000000099";
        server.Google.Email = "owner@example.com";
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(browser, AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, challenge));

        Assert.Equal("access_denied", RedirectQuery(response, AppRedirectUri)["error"]);
    }

    [Fact]
    public async Task Sign_in_is_refused_while_google_is_not_configured()
    {
        await using var server = new AuthTestServer(fakeGoogleSecret: false);
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(browser, AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, challenge));

        Assert.Equal("access_denied", RedirectQuery(response, AppRedirectUri)["error"]);
        Assert.Empty(server.Google.Requests);
    }

    [Fact]
    public async Task Pkce_is_required_and_plain_is_refused()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var (verifier, challenge) = NewPkce();

        var missing = AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, challenge);
        missing.Remove("code_challenge");
        missing.Remove("code_challenge_method");
        using var withoutPkce = await AuthorizeAsync(browser, missing);
        Assert.Equal("invalid_request", await AuthorizationErrorAsync(withoutPkce, AppRedirectUri));

        var plain = AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, verifier);
        plain["code_challenge_method"] = "plain";
        using var plainPkce = await AuthorizeAsync(browser, plain);
        Assert.Equal("invalid_request", await AuthorizationErrorAsync(plainPkce, AppRedirectUri));
        Assert.Empty(server.Google.Requests);
    }

    [Theory]
    [InlineData("spundee-app", "https://evil.example/callback")]
    [InlineData("spundee-app", "http://127.0.0.1:51234/other")]
    [InlineData("spundee-app", "http://192.168.1.5:51234/oauth2redirect")]
    [InlineData("spundee-app", "http://127.0.0.1:51234/oauth2redirect?x=1")]
    [InlineData("spundee-cli", AppRedirectUri)]
    [InlineData("unknown-client", AppRedirectUri)]
    [InlineData("claude-ai", "https://claude.ai/api/mcp/other_callback")]
    public async Task Unregistered_client_or_redirect_uri_gets_no_redirect(string clientId, string redirectUri)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(browser, AuthorizationRequest(clientId, redirectUri, "openid", challenge));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Empty(server.Google.Requests);
    }

    [Fact]
    public async Task Prompt_none_without_a_google_session_answers_login_required()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();
        var request = AuthorizationRequest("spundee-app", AppRedirectUri, AppScope, challenge);
        request["prompt"] = "none";

        using var response = await AuthorizeAsync(browser, request);

        Assert.Equal("login_required", RedirectQuery(response, AppRedirectUri)["error"]);
    }

    [Fact]
    public async Task Claude_code_signs_in_on_a_localhost_port_and_gets_an_mcp_token()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        var tokens = await SignInAsync(browser, "claude-code", "http://localhost:43210/callback", "mcp offline_access");

        Assert.True(tokens.TryGetProperty("refresh_token", out _));
        using var me = await GetMeAsync(browser, tokens.GetProperty("access_token").GetString());
        Assert.Equal(HttpStatusCode.Unauthorized, me.StatusCode);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("not-a-token")]
    public async Task Api_requires_a_valid_token(string? accessToken)
    {
        await using var server = new AuthTestServer();
        using var client = server.CreateBrowser();

        using var response = await GetMeAsync(client, accessToken);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        Assert.StartsWith("Bearer", response.Headers.WwwAuthenticate.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Access_token_works_in_the_authorization_header_only()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var token = (await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope))
            .GetProperty("access_token").GetString()!;

        using (var header = await GetMeAsync(browser, token))
        {
            Assert.Equal(HttpStatusCode.OK, header.StatusCode);
        }

        using (var query = await browser.GetAsync("/api/me?access_token=" + Uri.EscapeDataString(token), Ct))
        {
            Assert.Equal(HttpStatusCode.Unauthorized, query.StatusCode);
        }

        using var form = new FormUrlEncodedContent(new Dictionary<string, string> { ["access_token"] = token });
        using var request = new HttpRequestMessage(HttpMethod.Get, "/api/me") { Content = form };
        using var body = await browser.SendAsync(request, Ct);
        Assert.Equal(HttpStatusCode.Unauthorized, body.StatusCode);
    }

    [Fact]
    public async Task Production_settings_keep_the_refresh_token_reuse_leeway()
    {
        await using var server = new AuthTestServer("Production");

        var options = server.Factory.Services.GetRequiredService<IOptionsMonitor<OpenIddict.Server.OpenIddictServerOptions>>().CurrentValue;

        Assert.Equal(TimeSpan.FromSeconds(30), options.RefreshTokenReuseLeeway);
        Assert.Equal(TimeSpan.FromMinutes(15), options.AccessTokenLifetime);
        Assert.Equal(TimeSpan.FromDays(30), options.RefreshTokenLifetime);
    }

    [Fact]
    public async Task Paths_without_an_endpoint_need_a_token_too()
    {
        await using var server = new AuthTestServer();
        using var client = server.CreateBrowser();

        using var response = await client.GetAsync("/api/not-there", Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    [Fact]
    public async Task Mcp_token_cannot_call_the_app_api()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        // claude.ai sends the MCP URL as resource indicator (RFC 8707).
        var tokens = await SignInAsync(browser, "claude-ai", ClaudeAiRedirect, "mcp offline_access", resource: McpResource);
        using var response = await GetMeAsync(browser, tokens.GetProperty("access_token").GetString());

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        Assert.Contains("invalid_token", response.Headers.WwwAuthenticate.ToString(), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("api", null)]
    [InlineData("mcp", SpundeeServerFactory.Issuer + "/api")]
    public async Task Mcp_client_cannot_ask_for_the_app_api(string scope, string? resource)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(browser, AuthorizationRequest("claude-ai", ClaudeAiRedirect, scope, challenge, resource));

        Assert.Equal("invalid_request", await AuthorizationErrorAsync(response, ClaudeAiRedirect));
        Assert.Empty(server.Google.Requests);
    }

    [Fact]
    public async Task Refresh_tokens_rotate_and_reuse_revokes_the_chain()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);
        var first = tokens.GetProperty("refresh_token").GetString()!;

        var (status, refreshed) = await RefreshAsync(browser, "spundee-app", first);
        Assert.Equal(HttpStatusCode.OK, status);
        var second = refreshed.GetProperty("refresh_token").GetString()!;
        Assert.NotEqual(first, second);
        using (var me = await GetMeAsync(browser, refreshed.GetProperty("access_token").GetString()))
        {
            Assert.Equal(HttpStatusCode.OK, me.StatusCode);
        }

        // Within the reuse leeway (30 seconds) a redeemed token still works, so a client that
        // lost the refresh response can retry.
        var (retry, _) = await RefreshAsync(browser, "spundee-app", first);
        Assert.Equal(HttpStatusCode.OK, retry);

        // After it, a stolen, already used refresh token is refused, and the chain dies with it.
        server.Clock.Offset = TimeSpan.FromSeconds(31);
        var (reuse, reuseBody) = await RefreshAsync(browser, "spundee-app", first);
        Assert.Equal(HttpStatusCode.BadRequest, reuse);
        Assert.Equal("invalid_grant", reuseBody.GetProperty("error").GetString());
        var (afterReuse, _) = await RefreshAsync(browser, "spundee-app", second);
        Assert.Equal(HttpStatusCode.BadRequest, afterReuse);
    }

    [Fact]
    public async Task Refresh_token_of_one_client_does_not_work_for_another()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);

        var (status, _) = await RefreshAsync(browser, "spundee-cli", tokens.GetProperty("refresh_token").GetString()!);

        Assert.Equal(HttpStatusCode.BadRequest, status);
    }

    [Fact]
    public async Task Sign_out_revokes_the_refresh_and_access_tokens()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);
        var access = tokens.GetProperty("access_token").GetString()!;
        var refresh = tokens.GetProperty("refresh_token").GetString()!;

        foreach (var token in new[] { refresh, access })
        {
            var (status, _) = await PostTokenAsync(
                browser,
                new Dictionary<string, string> { ["client_id"] = "spundee-app", ["token"] = token },
                "/connect/revoke");
            Assert.Equal(HttpStatusCode.OK, status);
        }

        var (refreshStatus, _) = await RefreshAsync(browser, "spundee-app", refresh);
        Assert.Equal(HttpStatusCode.BadRequest, refreshStatus);
        using var me = await GetMeAsync(browser, access);
        Assert.Equal(HttpStatusCode.Unauthorized, me.StatusCode);
    }

    [Fact]
    public async Task Restoring_a_backup_does_not_bring_back_signed_out_tokens()
    {
        var root = Path.Combine(Path.GetTempPath(), "spundee-server-tests", Guid.NewGuid().ToString("N"));
        var target = Path.Combine(root, "target");
        var restored = Path.Combine(root, "restored");
        try
        {
            JsonElement signedOut;
            JsonElement stillSignedIn;
            await using (var source = new AuthTestServer(dataDirectory: Path.Combine(root, "source"), keepData: true))
            {
                using var browser = source.CreateBrowser();
                signedOut = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);
                stillSignedIn = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);

                await source.Factory.Services.GetRequiredService<BackupWriter>()
                    .CreateAsync(target, null, new BackupSettings(), force: true, Ct);

                foreach (var name in new[] { "refresh_token", "access_token" })
                {
                    var (status, _) = await PostTokenAsync(
                        browser,
                        new Dictionary<string, string> { ["client_id"] = "spundee-app", ["token"] = signedOut.GetProperty(name).GetString()! },
                        "/connect/revoke");
                    Assert.Equal(HttpStatusCode.OK, status);
                }
            }

            var result = await BackupRestorer.RestoreAsync(BackupRestorer.ResolveSnapshot(target), restored, null, Ct);
            Assert.True(result.RevokedTokens >= 4, $"{result.RevokedTokens} tokens revoked.");
            Assert.Equal(2, result.RevokedAuthorizations);

            await using var server = new AuthTestServer(dataDirectory: restored, keepData: true);
            using var client = server.CreateBrowser();
            foreach (var tokens in new[] { signedOut, stillSignedIn })
            {
                using var me = await GetMeAsync(client, tokens.GetProperty("access_token").GetString());
                Assert.Equal(HttpStatusCode.Unauthorized, me.StatusCode);
                var (status, body) = await RefreshAsync(client, "spundee-app", tokens.GetProperty("refresh_token").GetString()!);
                Assert.Equal(HttpStatusCode.BadRequest, status);
                Assert.Equal("invalid_grant", body.GetProperty("error").GetString());
            }

            // A new sign-in works, and so does its refresh.
            var again = await SignInAsync(client, "spundee-app", AppRedirectUri, AppScope);
            using var meAgain = await GetMeAsync(client, again.GetProperty("access_token").GetString());
            Assert.Equal(HttpStatusCode.OK, meAgain.StatusCode);
            var (refreshStatus, _) = await RefreshAsync(client, "spundee-app", again.GetProperty("refresh_token").GetString()!);
            Assert.Equal(HttpStatusCode.OK, refreshStatus);
        }
        finally
        {
            SqliteConnection.ClearAllPools();
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }

    [Fact]
    public async Task Keys_survive_a_restart_and_removal_from_the_allow_list_ends_access_at_refresh()
    {
        var data = SpundeeServerFactory.NewDataDirectory();
        string refresh;
        await using (var first = new AuthTestServer(dataDirectory: data, keepData: true))
        {
            using var browser = first.CreateBrowser();
            var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, AppScope);
            refresh = tokens.GetProperty("refresh_token").GetString()!;
        }

        // Same data folder: the signing and encryption keys come back from the secret store.
        await using (var second = new AuthTestServer(dataDirectory: data, keepData: true))
        {
            using var client = second.CreateBrowser();
            var (status, body) = await RefreshAsync(client, "spundee-app", refresh);
            Assert.Equal(HttpStatusCode.OK, status);
            refresh = body.GetProperty("refresh_token").GetString()!;
        }

        await using (var third = new AuthTestServer(dataDirectory: data, allowedSubjects: ["100000000000000000002"]))
        {
            using var client = third.CreateBrowser();
            var (status, body) = await RefreshAsync(client, "spundee-app", refresh);
            Assert.Equal(HttpStatusCode.BadRequest, status);
            Assert.Equal("invalid_grant", body.GetProperty("error").GetString());
        }
    }

    [Fact]
    public async Task Web_bff_client_is_confidential_with_a_secret_from_the_secret_store()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        const string redirect = SpundeeServerFactory.Issuer + "/bff/signin-oidc";

        string? secret;
        await using (var scope = server.Factory.Services.CreateAsyncScope())
        {
            secret = await scope.ServiceProvider.GetRequiredService<ISecretStore>()
                .GetAsync("oauth.client-secret.spundee-web", Ct);
        }

        Assert.False(string.IsNullOrEmpty(secret));
        var tokens = await SignInAsync(browser, "spundee-web", redirect, AppScope, clientSecret: secret);
        using var me = await GetMeAsync(browser, tokens.GetProperty("access_token").GetString());
        Assert.Equal(HttpStatusCode.OK, me.StatusCode);

        // Without its secret the client cannot redeem its own refresh token.
        var (status, body) = await RefreshAsync(browser, "spundee-web", tokens.GetProperty("refresh_token").GetString()!);
        Assert.Equal(HttpStatusCode.Unauthorized, status);
        Assert.Equal("invalid_client", body.GetProperty("error").GetString());
    }

    [Fact]
    public async Task Google_client_secret_comes_from_the_secret_store()
    {
        var data = SpundeeServerFactory.NewDataDirectory();
        await using (var first = new AuthTestServer(dataDirectory: data, keepData: true, fakeGoogleSecret: false))
        {
            await using var scope = first.Factory.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ISecretStore>()
                .SetAsync("google.client-secret", "from-the-store"u8.ToArray(), Ct);
        }

        // Read at start, so the owner restarts the service after `secrets set google.client-secret`.
        await using var second = new AuthTestServer(dataDirectory: data, fakeGoogleSecret: false);
        var options = second.Factory.Services.GetRequiredService<IOptionsMonitor<GoogleOptions>>()
            .Get(GoogleDefaults.AuthenticationScheme);
        Assert.Equal("from-the-store", options.ClientSecret);
        Assert.Equal(GoogleClientId, options.ClientId);
    }

    [Fact]
    public async Task Cancelled_or_forged_google_callback_is_refused()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var response = await browser.GetAsync("/signin-google?code=google-code&state=forged", Ct);

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Empty(server.Google.Requests);
    }

    [Fact]
    public async Task Production_refuses_oauth_requests_over_plain_http()
    {
        await using var server = new AuthTestServer("Production");
        using var https = server.CreateBrowser();
        using var http = server.Factory.CreateClient(new() { BaseAddress = new Uri("http://localhost"), AllowAutoRedirect = false });

        using var secure = await https.GetAsync("/.well-known/openid-configuration", Ct);
        using var plain = await http.GetAsync("/.well-known/openid-configuration", Ct);

        Assert.Equal(HttpStatusCode.OK, secure.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, plain.StatusCode);
    }

    [Theory]
    [InlineData("")]
    [InlineData("http://pc.example.ts.net")]
    [InlineData("https://pc.example.ts.net/spundee")]
    public void Server_refuses_to_start_without_a_valid_issuer(string issuer)
    {
        using var factory = new SpundeeServerFactory(
            "Production",
            settings: new Dictionary<string, string> { ["Spundee:Auth:Issuer"] = issuer });

        var error = Assert.Throws<InvalidOperationException>(() => factory.CreateClient());
        Assert.Contains("Spundee:Auth:Issuer", error.Message, StringComparison.Ordinal);
    }

    private static async Task<JsonElement> GetJsonAsync(HttpClient client, string path)
    {
        using var response = await client.GetAsync(path, Ct);
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return JsonSerializer.Deserialize<JsonElement>(await response.Content.ReadAsStringAsync(Ct));
    }

    private static List<string> Strings(JsonElement array) =>
        [.. array.EnumerateArray().Select(e => e.GetString()!)];
}
