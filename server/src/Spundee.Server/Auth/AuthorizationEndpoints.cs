using System.Security.Claims;
using Microsoft.AspNetCore;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Google;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using OpenIddict.Abstractions;
using OpenIddict.Server.AspNetCore;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Auth;

/// <summary>
/// The OAuth endpoints that need the server's own logic (OpenIddict passthrough): the
/// authorization endpoint, which signs the user in with Google and applies the allow-list, and the
/// token endpoint, which checks the allow-list again on every code exchange and refresh.
/// OpenIddict validates the protocol (client, redirect URI, PKCE, scopes, resources) before
/// these handlers run. Plus the protected resource metadata of <c>/mcp</c> (RFC 9728).
/// </summary>
internal static partial class AuthorizationEndpoints
{
    public const string AuthorizePath = "/connect/authorize";
    public const string TokenPath = "/connect/token";
    public const string RevocationPath = "/connect/revoke";
    public const string GoogleCallbackPath = "/signin-google";
    public const string McpResourceMetadataPath = "/.well-known/oauth-protected-resource" + OAuthServerInfo.McpPath;

    /// <summary>Claim of the external Google cookie that carries Google's <c>email_verified</c>.</summary>
    public const string EmailVerifiedClaim = "email_verified";

    private const string McpOwnerOnly = "Only the owner of this server can connect to its MCP endpoint.";

    // Without offline_access, which is no scope of the resource (MCP authorization). Claude adds it
    // because the authorization server metadata lists it.
    private static readonly string[] McpScopesSupported = [OAuthServerInfo.McpScope];
    private static readonly string[] BearerMethodsSupported = ["header"];

    public static IEndpointRouteBuilder MapAuthorizationEndpoints(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapMethods(AuthorizePath, [HttpMethods.Get, HttpMethods.Post], AuthorizeAsync)
            .AllowAnonymous()
            .ExcludeFromDescription();
        endpoints.MapPost(TokenPath, ExchangeAsync)
            .AllowAnonymous()
            .ExcludeFromDescription();
        endpoints.MapGet(McpResourceMetadataPath, (OAuthServerInfo server) => Results.Json(new Dictionary<string, object>
        {
            ["resource"] = server.McpResource,
            ["authorization_servers"] = new[] { server.Issuer.AbsoluteUri },
            ["scopes_supported"] = McpScopesSupported,
            ["bearer_methods_supported"] = BearerMethodsSupported,
            ["resource_name"] = "Spundee",
        }))
            .AllowAnonymous()
            .ExcludeFromDescription();
        return endpoints;
    }

    private static async Task<IResult> AuthorizeAsync(
        HttpContext context,
        SignInGate gate,
        OAuthServerInfo server,
        SpundeeDbContext db,
        TimeProvider time,
        ILoggerFactory loggerFactory)
    {
        var request = context.GetOpenIddictServerRequest()
            ?? throw new InvalidOperationException("The OpenID Connect request cannot be retrieved.");
        var logger = loggerFactory.CreateLogger(typeof(AuthorizationEndpoints));

        if (!gate.IsGoogleConfigured)
        {
            return Refuse(Errors.AccessDenied, "Sign-in is not configured on this server.");
        }

        var external = await context.AuthenticateAsync(AuthSetup.ExternalScheme);
        if (!external.Succeeded)
        {
            if (request.HasPromptValue(PromptValues.None))
            {
                return Refuse(Errors.LoginRequired, "The user is not signed in.");
            }

            // Sign in with Google, then come back here with the same request.
            var parameters = context.Request.HasFormContentType
                ? context.Request.Form.ToList()
                : context.Request.Query.ToList();
            var properties = new GoogleChallengeProperties
            {
                RedirectUri = context.Request.PathBase + context.Request.Path + QueryString.Create(parameters),
                // Let a user with several Google accounts pick the right one.
                Prompt = "select_account",
            };
            return Results.Challenge(properties, [GoogleDefaults.AuthenticationScheme]);
        }

        // The Google sign-in is used once: every authorization request goes through Google again.
        await context.SignOutAsync(AuthSetup.ExternalScheme);

        var googleSubject = external.Principal.FindFirstValue(ClaimTypes.NameIdentifier);
        var emailVerified = external.Principal.FindFirstValue(EmailVerifiedClaim) == "true";
        if (!gate.IsAllowed(googleSubject, emailVerified))
        {
            // The subject (not the e-mail address) is logged so the owner can add it to the allow-list.
            LogRefused(logger, googleSubject ?? "(none)", emailVerified);
            return Refuse(Errors.AccessDenied, "This Google account is not allowed to use this server.");
        }

        // OpenIddict has checked the scopes and resource indicators against the client's
        // permissions. A client that asks for a resource by scope only (the app) gets the
        // resource of that scope as the audience.
        var scopes = request.GetScopes();
        var resources = request.GetResources()
            .Concat(scopes.Select(server.ResourceOfScope).OfType<string>())
            .Distinct(StringComparer.Ordinal)
            .ToList();
        if (resources.Contains(server.McpResource, StringComparer.Ordinal) && !gate.IsOwner(googleSubject))
        {
            LogMcpRefused(logger, request.ClientId ?? "(none)");
            return Refuse(Errors.AccessDenied, McpOwnerOnly);
        }

        var now = time.GetUtcNow().UtcDateTime;
        var user = await db.Users.SingleOrDefaultAsync(u => u.GoogleSubject == googleSubject, context.RequestAborted);
        if (user is null)
        {
            user = new SpundeeUser { Id = Guid.NewGuid(), GoogleSubject = googleSubject!, CreatedAtUtc = now };
            db.Users.Add(user);
        }

        user.Email = external.Principal.FindFirstValue(ClaimTypes.Email);
        user.DisplayName = external.Principal.FindFirstValue(ClaimTypes.Name);
        user.LastSignInAtUtc = now;
        await db.SaveChangesAsync(context.RequestAborted);

        var identity = new ClaimsIdentity(
            authenticationType: TokenValidationParameters.DefaultAuthenticationType,
            nameType: Claims.Name,
            roleType: Claims.Role);
        identity.SetClaim(Claims.Subject, user.Id.ToString())
            .SetClaim(Claims.Name, user.DisplayName)
            .SetClaim(Claims.Email, user.Email);

        identity.SetScopes(scopes);
        identity.SetResources(resources);
        identity.SetDestinations(Destinations);

        LogSignedIn(logger, user.Id, request.ClientId ?? "(none)");
        return Results.SignIn(new ClaimsPrincipal(identity), properties: null, OpenIddictServerAspNetCoreDefaults.AuthenticationScheme);
    }

    private static async Task<IResult> ExchangeAsync(HttpContext context, SignInGate gate, OAuthServerInfo server, SpundeeDbContext db)
    {
        var request = context.GetOpenIddictServerRequest()
            ?? throw new InvalidOperationException("The OpenID Connect request cannot be retrieved.");
        if (!request.IsAuthorizationCodeGrantType() && !request.IsRefreshTokenGrantType())
        {
            return Refuse(Errors.UnsupportedGrantType, "The grant type is not supported.");
        }

        // The principal stored in the code or refresh token (OpenIddict validated the token,
        // the client and the PKCE verifier).
        var result = await context.AuthenticateAsync(OpenIddictServerAspNetCoreDefaults.AuthenticationScheme);
        var subject = result.Principal?.GetClaim(Claims.Subject);
        var user = Guid.TryParse(subject, out var id)
            ? await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == id, context.RequestAborted)
            : null;

        // Removing a subject from the allow-list ends that user's access at the next refresh.
        if (result.Principal is null || user is null || !gate.IsAllowed(user.GoogleSubject, emailVerified: true))
        {
            return Refuse(Errors.InvalidGrant, "The account is no longer allowed to use this server.");
        }

        // The same for the owner setting and a sign-in for /mcp.
        if (result.Principal.HasResource(server.McpResource) && !gate.IsOwner(user.GoogleSubject))
        {
            return Refuse(Errors.InvalidGrant, McpOwnerOnly);
        }

        var identity = new ClaimsIdentity(
            result.Principal.Claims,
            authenticationType: TokenValidationParameters.DefaultAuthenticationType,
            nameType: Claims.Name,
            roleType: Claims.Role);
        identity.SetClaim(Claims.Name, user.DisplayName)
            .SetClaim(Claims.Email, user.Email);
        identity.SetDestinations(Destinations);

        return Results.SignIn(new ClaimsPrincipal(identity), properties: null, OpenIddictServerAspNetCoreDefaults.AuthenticationScheme);
    }

    private static IResult Refuse(string error, string description) => Results.Forbid(
        new AuthenticationProperties(new Dictionary<string, string?>
        {
            [OpenIddictServerAspNetCoreConstants.Properties.Error] = error,
            [OpenIddictServerAspNetCoreConstants.Properties.ErrorDescription] = description,
        }),
        [OpenIddictServerAspNetCoreDefaults.AuthenticationScheme]);

    // Only the subject and the name go into access tokens; the e-mail address goes into the
    // identity token alone, and only when the client asked for it.
    private static IEnumerable<string> Destinations(Claim claim)
    {
        switch (claim.Type)
        {
            case Claims.Subject:
                yield return OpenIddictConstants.Destinations.AccessToken;
                yield return OpenIddictConstants.Destinations.IdentityToken;
                yield break;
            case Claims.Name:
                yield return OpenIddictConstants.Destinations.AccessToken;
                if (claim.Subject?.HasScope(Scopes.Profile) == true)
                {
                    yield return OpenIddictConstants.Destinations.IdentityToken;
                }

                yield break;
            case Claims.Email:
                if (claim.Subject?.HasScope(Scopes.Email) == true)
                {
                    yield return OpenIddictConstants.Destinations.IdentityToken;
                }

                yield break;
            default:
                // Anything else (for example internal claims) stays on the server.
                yield break;
        }
    }

    [LoggerMessage(Level = LogLevel.Warning, Message =
        "Sign-in refused for Google subject {GoogleSubject} (email_verified: {EmailVerified}): not on the allow-list.")]
    private static partial void LogRefused(ILogger logger, string googleSubject, bool emailVerified);

    [LoggerMessage(Level = LogLevel.Warning, Message =
        "Sign-in for /mcp refused for client {ClientId}: the account is not the owner (Spundee:Auth:OwnerGoogleSubject).")]
    private static partial void LogMcpRefused(ILogger logger, string clientId);

    [LoggerMessage(Level = LogLevel.Information, Message = "User {UserId} signed in for client {ClientId}.")]
    private static partial void LogSignedIn(ILogger logger, Guid userId, string clientId);
}

/// <summary>The allow-list check (ADR-0021): a listed Google subject with a verified e-mail address.</summary>
internal sealed class SignInGate(IOptions<AuthSettings> options, IOptionsMonitor<GoogleOptions> google)
{
    private readonly HashSet<string> allowed = new(
        options.Value.AllowedGoogleSubjects.Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => s.Trim()),
        StringComparer.Ordinal);

    /// <summary>
    /// Stands in for a missing Google client id or secret: the Google handler refuses empty values,
    /// which would fail every request, not only sign-ins.
    /// </summary>
    public const string NotConfigured = "not-configured";

    /// <summary>True when the Google client id (configuration) and secret (secret store) are both set.</summary>
    public bool IsGoogleConfigured
    {
        get
        {
            var current = google.Get(GoogleDefaults.AuthenticationScheme);
            return current.ClientId != NotConfigured && current.ClientSecret != NotConfigured;
        }
    }

    public bool IsAllowed(string? googleSubject, bool emailVerified) =>
        emailVerified && !string.IsNullOrEmpty(googleSubject) && allowed.Contains(googleSubject);

    /// <summary>True when an owner is configured and on the allow-list.</summary>
    public bool HasOwner => IsOwner(options.Value.OwnerGoogleSubject?.Trim());

    /// <summary>True for the owner's Google subject, as long as it is on the allow-list.</summary>
    public bool IsOwner(string? googleSubject) =>
        IsAllowed(googleSubject, emailVerified: true)
        && string.Equals(googleSubject, options.Value.OwnerGoogleSubject?.Trim(), StringComparison.Ordinal);
}
