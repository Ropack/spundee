using System.Text.Json;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authentication.Google;
using Microsoft.AspNetCore.Authorization;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using OpenIddict.Abstractions;
using OpenIddict.Server;
using OpenIddict.Validation.AspNetCore;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Auth;

/// <summary>
/// Accounts and sign-in (ADR-0021, TREK-26): the server is its own OAuth 2.1 / OpenID Connect
/// authorization server (OpenIddict) with Google as the only identity provider, an allow-list of
/// Google subjects and pre-registered clients only. Every endpoint requires an app API token
/// unless it opts out explicitly (<c>/health</c>, the OAuth endpoints and their metadata).
/// </summary>
internal static class AuthSetup
{
    /// <summary>Short-lived cookie that holds the Google identity between the callback and the authorization endpoint.</summary>
    public const string ExternalScheme = "Spundee.External";

    public const string ExternalCookieName = "__Host-spundee-signin";

    private const string RateLimiterPolicy = "SignIn";

    public static IServiceCollection AddSpundeeAuth(
        this IServiceCollection services,
        IConfiguration configuration,
        IHostEnvironment environment,
        bool generatingOpenApiDocument)
    {
        var settings = new AuthSettings();
        configuration.GetSection(AuthSettings.SectionName).Bind(settings);
        services.AddOptions<AuthSettings>().Bind(configuration.GetSection(AuthSettings.SectionName));

        // The build-time OpenAPI generator runs without machine settings.
        var server = generatingOpenApiDocument && string.IsNullOrWhiteSpace(settings.Issuer)
            ? new OAuthServerInfo(new Uri("https://localhost/"))
            : OAuthServerInfo.FromSettings(settings);
        services.AddSingleton(server);
        services.AddSingleton<AuthState>();
        services.AddSingleton<SignInGate>();
        services.AddSingleton<IConfigureOptions<OpenIddictServerOptions>, OAuthKeyOptionsSetup>();

        services.AddOpenIddict()
            .AddCore(options =>
            {
                options.UseEntityFrameworkCore().UseDbContext<SpundeeDbContext>();
                options.ReplaceApplicationManager(typeof(LoopbackRedirectApplicationManager<>));
            })
            .AddServer(options =>
            {
                options.SetIssuer(server.Issuer);
                options.SetAuthorizationEndpointUris(AuthorizationEndpoints.AuthorizePath.TrimStart('/'))
                    .SetTokenEndpointUris(AuthorizationEndpoints.TokenPath.TrimStart('/'))
                    .SetRevocationEndpointUris(AuthorizationEndpoints.RevocationPath.TrimStart('/'))
                    .SetJsonWebKeySetEndpointUris(".well-known/jwks")
                    // OpenID Connect discovery, and the same document at the RFC 8414 path that
                    // MCP clients look up.
                    .SetConfigurationEndpointUris(
                        ".well-known/openid-configuration",
                        ".well-known/oauth-authorization-server");

                options.AllowAuthorizationCodeFlow().AllowRefreshTokenFlow();
                options.RequireProofKeyForCodeExchange();
                options.Configure(o => o.CodeChallengeMethods.Remove(CodeChallengeMethods.Plain));

                // Public clients (the app, the CLI, claude.ai, Claude Code) authenticate with PKCE
                // only; say so in the metadata, which MCP clients read.
                options.AddEventHandler<OpenIddictServerEvents.HandleConfigurationRequestContext>(handler =>
                    handler.UseInlineHandler(context =>
                    {
                        context.TokenEndpointAuthenticationMethods.Add(ClientAuthenticationMethods.None);
                        context.RevocationEndpointAuthenticationMethods.Add(ClientAuthenticationMethods.None);
                        return default;
                    }));

                options.RegisterScopes(
                    Scopes.OpenId,
                    Scopes.Profile,
                    Scopes.Email,
                    Scopes.OfflineAccess,
                    OAuthServerInfo.ApiScope,
                    OAuthServerInfo.McpScope);
                options.RegisterResources(server.ApiResource, server.McpResource);

                // Refresh tokens rotate (OpenIddict's rolling refresh tokens, the default): each
                // use returns a new one, and reusing a redeemed one revokes the whole chain.
                options.SetAccessTokenLifetime(settings.AccessTokenLifetime)
                    .SetRefreshTokenLifetime(settings.RefreshTokenLifetime)
                    .SetAuthorizationCodeLifetime(TimeSpan.FromMinutes(2));

                var aspNetCore = options.UseAspNetCore()
                    .EnableAuthorizationEndpointPassthrough()
                    .EnableTokenEndpointPassthrough();
                if (environment.IsDevelopment())
                {
                    // Production requires HTTPS as the server sees it (forwarded headers, TREK-108).
                    aspNetCore.DisableTransportSecurityRequirement();
                }
            })
            .AddValidation(options =>
            {
                // Tokens of this server only, checked against the token table so a revoked access
                // token stops working at once.
                options.UseLocalServer();
                options.EnableTokenEntryValidation();
                options.UseAspNetCore();
            });

        services.AddAuthentication()
            .AddCookie(ExternalScheme, options =>
            {
                options.Cookie.Name = ExternalCookieName;
                options.Cookie.HttpOnly = true;
                options.Cookie.SecurePolicy = CookieSecurePolicy.Always;
                // Lax: the cookie is set on the top-level redirect back from Google.
                options.Cookie.SameSite = SameSiteMode.Lax;
                options.Cookie.Path = "/";
                options.ExpireTimeSpan = TimeSpan.FromMinutes(10);
                options.SlidingExpiration = false;
                options.Events.OnRedirectToLogin = context =>
                {
                    context.Response.StatusCode = StatusCodes.Status401Unauthorized;
                    return Task.CompletedTask;
                };
            })
            .AddGoogle(options =>
            {
                options.SignInScheme = ExternalScheme;
                options.CallbackPath = AuthorizationEndpoints.GoogleCallbackPath;
                options.CorrelationCookie.SecurePolicy = CookieSecurePolicy.Always;
                // The OpenID Connect user info endpoint: it returns sub and email_verified.
                options.UserInformationEndpoint = "https://openidconnect.googleapis.com/v1/userinfo";
                options.Scope.Clear();
                options.Scope.Add(Scopes.OpenId);
                options.Scope.Add(Scopes.Email);
                options.Scope.Add(Scopes.Profile);
                options.ClaimActions.Clear();
                options.ClaimActions.MapJsonKey(System.Security.Claims.ClaimTypes.NameIdentifier, "sub");
                options.ClaimActions.MapJsonKey(System.Security.Claims.ClaimTypes.Email, "email");
                options.ClaimActions.MapJsonKey(System.Security.Claims.ClaimTypes.Name, "name");
                options.ClaimActions.MapCustomJson(AuthorizationEndpoints.EmailVerifiedClaim, user =>
                    user.TryGetProperty("email_verified", out var value)
                    && (value.ValueKind == JsonValueKind.True
                        || (value.ValueKind == JsonValueKind.String && value.GetString() == "true"))
                        ? "true"
                        : "false");
                options.Events.OnRemoteFailure = context =>
                {
                    // Cancelled at Google, or a stale or forged callback.
                    context.Response.StatusCode = StatusCodes.Status400BadRequest;
                    context.Response.ContentType = "text/plain; charset=utf-8";
                    context.HandleResponse();
                    return context.Response.WriteAsync(
                        "Sign-in was cancelled or failed. Close this page and start the sign-in again.",
                        context.HttpContext.RequestAborted);
                };
            });
        services.AddOptions<GoogleOptions>(GoogleDefaults.AuthenticationScheme)
            .Configure<AuthState>((options, state) =>
            {
                options.ClientId = string.IsNullOrWhiteSpace(settings.GoogleClientId)
                    ? SignInGate.NotConfigured
                    : settings.GoogleClientId;
                options.ClientSecret = state.GoogleClientSecret ?? SignInGate.NotConfigured;
            });

        services.AddSingleton<IAuthorizationMiddlewareResultHandler, AudienceChallengeResultHandler>();
        services.AddAuthorizationBuilder()
            .AddPolicy(OAuthServerInfo.ApiPolicy, policy => RequireAudience(policy, server.ApiResource))
            .AddPolicy(OAuthServerInfo.McpPolicy, policy => RequireAudience(policy, server.McpResource))
            // Every endpoint without its own authorization metadata needs an app API token.
            .SetFallbackPolicy(RequireAudience(new AuthorizationPolicyBuilder(), server.ApiResource).Build());

        services.AddRateLimiter(options =>
        {
            options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
            options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
                IsSignInPath(context.Request.Path)
                    // The client address; behind the tunnel it comes from the forwarded headers (TREK-108).
                    ? RateLimitPartition.GetFixedWindowLimiter(
                        RateLimiterPolicy + ":" + context.Connection.RemoteIpAddress,
                        _ => new FixedWindowRateLimiterOptions
                        {
                            PermitLimit = settings.SignInRequestsPerMinute,
                            Window = TimeSpan.FromMinutes(1),
                            QueueLimit = 0,
                        })
                    : RateLimitPartition.GetNoLimiter(string.Empty));
        });

        if (!generatingOpenApiDocument)
        {
            services.AddHostedService<AuthInitializer>();
        }

        return services;
    }

    private static AuthorizationPolicyBuilder RequireAudience(AuthorizationPolicyBuilder policy, string audience) =>
        policy.AddAuthenticationSchemes(OpenIddictValidationAspNetCoreDefaults.AuthenticationScheme)
            .RequireAuthenticatedUser()
            .AddRequirements(new AudienceRequirement(audience));

    private static bool IsSignInPath(PathString path) =>
        path.StartsWithSegments("/connect", StringComparison.OrdinalIgnoreCase)
        || path.StartsWithSegments(AuthorizationEndpoints.GoogleCallbackPath, StringComparison.OrdinalIgnoreCase);

    /// <summary>Rate limiting, authentication and authorization, then the OAuth endpoints.</summary>
    public static WebApplication UseSpundeeAuth(this WebApplication app)
    {
        // Before authentication: OpenIddict answers the token endpoint inside the authentication step.
        app.UseRateLimiter();
        app.UseAuthentication();
        app.UseAuthorization();
        app.MapAuthorizationEndpoints();
        return app;
    }
}

/// <summary>Gives OpenIddict the token keys from the secret store (<see cref="AuthState"/>).</summary>
internal sealed class OAuthKeyOptionsSetup(AuthState state) : IConfigureOptions<OpenIddictServerOptions>
{
    public void Configure(OpenIddictServerOptions options)
    {
        var keys = state.Keys;
        options.SigningCredentials.Add(new SigningCredentials(keys.SigningKey, SecurityAlgorithms.RsaSha256));
        options.EncryptionCredentials.Add(new EncryptingCredentials(
            keys.EncryptionKey,
            SecurityAlgorithms.RsaOAEP,
            SecurityAlgorithms.Aes256CbcHmacSha512));
    }
}
