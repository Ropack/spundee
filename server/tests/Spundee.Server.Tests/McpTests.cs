using System.Net;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.DependencyInjection;
using ModelContextProtocol.Client;
using ModelContextProtocol.Server;
using Spundee.Server.Auth;
using Spundee.Server.Mcp;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

/// <summary>The MCP endpoint (ADR-0029): who gets in, how a client finds the sign-in, and the tools.</summary>
public sealed class McpTests
{
    private const string PartnerSubject = "100000000000000000002";
    private const string Resource = SpundeeServerFactory.Issuer + "/mcp";
    private const string Scope = "mcp offline_access";
    private const string ClaudeAi = "claude-ai";
    private const string ClaudeAiRedirect = "https://claude.ai/api/mcp/auth_callback";

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Owner_connects_and_sees_only_the_status_tool()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        browser.DefaultRequestHeaders.Authorization = new("Bearer", await McpTokenAsync(browser));

        await using var transport = new HttpClientTransport(
            new HttpClientTransportOptions
            {
                Endpoint = new Uri(Resource),
                TransportMode = HttpTransportMode.StreamableHttp,
            },
            browser);
        await using var client = await McpClient.CreateAsync(transport, cancellationToken: Ct);
        var tools = await client.ListToolsAsync(cancellationToken: Ct);
        var result = await client.CallToolAsync("connection_status", cancellationToken: Ct);

        // A tool with ledger data needs TREK-125 first: the server refuses to start without it.
        var tool = Assert.Single(tools);
        Assert.Equal("connection_status", tool.Name);
        Assert.True(tool.ProtocolTool.Annotations?.ReadOnlyHint);
        // The injected services and the user are not arguments the model could fill in.
        Assert.False(tool.JsonSchema.TryGetProperty("properties", out var arguments) && arguments.EnumerateObject().Any());
        Assert.NotEqual(true, result.IsError);
        var status = JsonSerializer.SerializeToElement(result.StructuredContent);
        Assert.Equal("Test Owner", status.GetProperty("signedInAs").GetString());
        Assert.False(status.GetProperty("ledgerAvailable").GetBoolean());
    }

    /// <summary>Some connections of Claude still open with <c>initialize</c> (protocol before 2026-07-28).</summary>
    [Fact]
    public async Task Initialize_handshake_is_answered_without_a_session_and_not_cached()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var response = await PostAsync(browser, await McpTokenAsync(browser));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Contains("\"serverInfo\"", await response.Content.ReadAsStringAsync(Ct), StringComparison.Ordinal);
        Assert.False(response.Headers.Contains("Mcp-Session-Id"));
        Assert.Contains("no-store", response.Headers.CacheControl?.ToString(), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("POST")]
    [InlineData("GET")]
    [InlineData("DELETE")]
    [InlineData("HEAD")]
    [InlineData("PUT")]
    [InlineData("PATCH")]
    [InlineData("OPTIONS")]
    public async Task Without_a_token_the_401_names_the_resource_metadata_and_the_scope(string method)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        using var request = new HttpRequestMessage(new HttpMethod(method), "/mcp");

        using var response = await browser.SendAsync(request, Ct);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
        AssertMcpChallenge(response);
        // The MCP SDK sets no-store on its own answers only.
        Assert.True(response.Headers.CacheControl?.NoStore);
    }

    [Fact]
    public async Task Invalid_or_app_api_token_gets_the_same_challenge_with_invalid_token()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var app = (await SignInAsync(browser, "spundee-app", AppRedirectUri, "openid api")).GetProperty("access_token").GetString()!;

        foreach (var token in new[] { "not-a-token", app })
        {
            using var response = await PostAsync(browser, token);

            Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
            AssertMcpChallenge(response);
            Assert.Contains("error=\"invalid_token\"", response.Headers.WwwAuthenticate.ToString(), StringComparison.Ordinal);
        }
    }

    [Theory]
    [InlineData("GET")]
    [InlineData("DELETE")]
    [InlineData("HEAD")]
    [InlineData("PUT")]
    [InlineData("PATCH")]
    [InlineData("OPTIONS")]
    public async Task There_are_no_sessions_or_streams(string method)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        using var request = new HttpRequestMessage(new HttpMethod(method), "/mcp");
        request.Headers.Authorization = new("Bearer", await McpTokenAsync(browser));

        using var response = await browser.SendAsync(request, Ct);

        Assert.Equal(HttpStatusCode.MethodNotAllowed, response.StatusCode);
        Assert.Equal(["POST"], response.Content.Headers.Allow);
        Assert.True(response.Headers.CacheControl?.NoStore);
    }

    /// <summary>
    /// The guard of ADR-0029: no tool that could reach the ledger while <c>claude-ai</c> is public.
    /// </summary>
    [Fact]
    public async Task Server_does_not_start_with_another_tool_while_a_client_of_mcp_is_public()
    {
        await using var factory = new SpundeeServerFactory(services: services =>
            services.AddSingleton(McpServerTool.Create(() => "made up", new() { Name = "transactions" })));

        var error = Assert.ThrowsAny<Exception>(() => factory.CreateBrowser());

        Assert.Contains("transactions", error.Message, StringComparison.Ordinal);
        Assert.Contains("claude-ai", error.Message, StringComparison.Ordinal);
        Assert.Contains("TREK-125", error.Message, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("connection_status", false, "mcp", true)]
    [InlineData("transactions", true, "mcp", true)]
    [InlineData("transactions", false, "api", true)]
    [InlineData("transactions", false, "mcp", false)]
    public void Ledger_tools_need_confidential_clients(string tool, bool confidential, string resource, bool allowed)
    {
        var client = new OAuthClientSettings { Confidential = confidential };
        client.Resources.Add(resource);

        var error = Record.Exception(() => McpSetup.RequireConfidentialClientsForLedgerTools(
            [tool], [KeyValuePair.Create(ClaudeAi, client)]));

        Assert.Equal(allowed, error is null);
    }

    [Theory]
    [InlineData("https://evil.example", HttpStatusCode.Forbidden)]
    [InlineData("null", HttpStatusCode.Forbidden)]
    [InlineData(SpundeeServerFactory.Issuer, HttpStatusCode.OK)]
    public async Task Foreign_origin_is_refused(string origin, HttpStatusCode expected)
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();

        using var response = await PostAsync(browser, await McpTokenAsync(browser), origin);

        Assert.Equal(expected, response.StatusCode);
    }

    [Theory]
    [InlineData(PartnerSubject, OwnerSubject, Scope, null)]
    // The resource indicator alone, as well as the scope alone.
    [InlineData(PartnerSubject, OwnerSubject, "offline_access", Resource)]
    // No owner configured: nobody is the owner.
    [InlineData(OwnerSubject, "", Scope, Resource)]
    public async Task Allowed_account_that_is_not_the_owner_gets_no_code(
        string subject, string owner, string scope, string? resource)
    {
        await using var server = PartnerServer(owner: owner);
        server.Google.Subject = subject;
        using var browser = server.CreateBrowser();
        var (_, challenge) = NewPkce();

        using var response = await AuthorizeAsync(
            browser, AuthorizationRequest(ClaudeAi, ClaudeAiRedirect, scope, challenge, resource));

        var query = RedirectQuery(response, ClaudeAiRedirect);
        Assert.Equal("access_denied", query["error"]);
        Assert.False(query.ContainsKey("code"));
    }

    [Fact]
    public async Task Tokens_of_a_former_owner_stop_working_and_cannot_be_refreshed()
    {
        var data = SpundeeServerFactory.NewDataDirectory();
        string access;
        string refresh;
        await using (var before = PartnerServer(data, keepData: true))
        {
            using var browser = before.CreateBrowser();
            var tokens = await SignInAsync(browser, ClaudeAi, ClaudeAiRedirect, Scope, Resource);
            access = tokens.GetProperty("access_token").GetString()!;
            refresh = tokens.GetProperty("refresh_token").GetString()!;
            using var works = await PostAsync(browser, access);
            Assert.Equal(HttpStatusCode.OK, works.StatusCode);
        }

        // The same account, still on the allow-list; the owner is now the other one.
        await using var after = PartnerServer(data, owner: PartnerSubject);
        using var client = after.CreateBrowser();

        using var response = await PostAsync(client, access);
        var (status, body) = await RefreshAsync(client, ClaudeAi, refresh);

        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, status);
        Assert.Equal("invalid_grant", body.GetProperty("error").GetString());
    }

    private static AuthTestServer PartnerServer(
        string? dataDirectory = null, bool keepData = false, string owner = OwnerSubject) => new(
        dataDirectory: dataDirectory,
        keepData: keepData,
        allowedSubjects: [OwnerSubject, PartnerSubject],
        settings: new Dictionary<string, string> { ["Spundee:Auth:OwnerGoogleSubject"] = owner });

    private static async Task<string> McpTokenAsync(HttpClient browser) =>
        (await SignInAsync(browser, ClaudeAi, ClaudeAiRedirect, Scope, Resource)).GetProperty("access_token").GetString()!;

    private static async Task<HttpResponseMessage> PostAsync(HttpClient client, string token, string? origin = null)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "/mcp")
        {
            Content = new StringContent(
                """
                {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
                """,
                Encoding.UTF8,
                "application/json"),
        };
        request.Headers.Authorization = new("Bearer", token);
        request.Headers.Accept.ParseAdd("application/json, text/event-stream");
        if (origin is not null)
        {
            request.Headers.Add("Origin", origin);
        }

        return await client.SendAsync(request, Ct);
    }

    private static void AssertMcpChallenge(HttpResponseMessage response)
    {
        var challenge = response.Headers.WwwAuthenticate.ToString();
        Assert.StartsWith("Bearer ", challenge, StringComparison.Ordinal);
        Assert.Contains(
            $"resource_metadata=\"{SpundeeServerFactory.Issuer}/.well-known/oauth-protected-resource/mcp\"",
            challenge,
            StringComparison.Ordinal);
        Assert.Contains("scope=\"mcp\"", challenge, StringComparison.Ordinal);
    }
}
