using System.Security.Claims;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authentication.OpenIdConnect;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using OpenIddict.Abstractions;
using OpenIddict.Validation.AspNetCore;
using Spundee.Server.Auth;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Web;

/// <summary>
/// Sign-in of the web frontend (ADR-0023, ADR-0028): the server is a confidential client of its
/// own OAuth server and keeps the tokens in a server-side session. The browser gets one cookie,
/// which counts only on requests that also carry the <see cref="CsrfHeader"/>.
/// </summary>
internal static class WebAuthSetup
{
    /// <summary>The session cookie.</summary>
    public const string SessionScheme = "Spundee.Web";

    /// <summary>The OpenID Connect client that signs in at this server's own OAuth endpoints.</summary>
    public const string OidcScheme = "Spundee.Web.Oidc";

    /// <summary>Picks the bearer token or the session cookie, for the app API.</summary>
    public const string ApiScheme = "Spundee.Api";

    /// <summary>
    /// Browsers that know the <c>__Host-Http-</c> prefix accept the cookie only from a response
    /// header, never from a script; for the others it is a normal <c>__Host-</c> cookie.
    /// </summary>
    public const string SessionCookieName = "__Host-Http-spundee-web";

    /// <summary>A cross-site form cannot send a custom header, and a cross-site script needs CORS, which is off.</summary>
    public const string CsrfHeader = "X-Spundee-Csrf";

    public const string ClientId = "spundee-web";

    public const string CallbackPath = "/bff/signin-oidc";

    public static IServiceCollection AddSpundeeWebAuth(this IServiceCollection services, IConfiguration configuration)
    {
        var settings = new WebSettings();
        configuration.GetSection(WebSettings.SectionName).Bind(settings);
        services.AddSingleton(settings);
        services.AddSingleton<WebSessionStore>();
        services.AddSingleton<WebTokenClient>();
        services.AddHttpContextAccessor();
        services.AddSingleton(sp => OwnServerTransport.Loopback(sp.GetRequiredService<IServer>()));
        services.AddSingleton<OwnServerHandler>();

        services.AddAuthentication()
            .AddPolicyScheme(ApiScheme, displayName: null, options => options.ForwardDefaultSelector = SelectScheme)
            .AddCookie(SessionScheme, options =>
            {
                options.Cookie.Name = SessionCookieName;
                options.Cookie.HttpOnly = true;
                options.Cookie.SecurePolicy = CookieSecurePolicy.Always;
                options.Cookie.SameSite = SameSiteMode.Strict;
                options.Cookie.Path = "/";
                // The absolute lifetime. The session store ends idle sessions.
                options.ExpireTimeSpan = settings.MaxLifetime;
                options.SlidingExpiration = false;
                options.Events.OnValidatePrincipal = ValidateSessionAsync;
                // An API answers with a status, never with a redirect to a login page.
                options.Events.OnRedirectToLogin = context => Status(context.Response, StatusCodes.Status401Unauthorized);
                options.Events.OnRedirectToAccessDenied = context => Status(context.Response, StatusCodes.Status403Forbidden);
            })
            .AddOpenIdConnect(OidcScheme, _ => { });
        services.AddOptions<CookieAuthenticationOptions>(SessionScheme)
            .Configure<WebSessionStore>((options, store) => options.SessionStore = store);
        // Configured on first use, after the auth initializer has read the keys and the secret.
        services.AddOptions<OpenIdConnectOptions>(OidcScheme)
            .Configure<OAuthServerInfo, AuthState, OwnServerHandler>(ConfigureOidc);
        return services;
    }

    private static string SelectScheme(HttpContext context) =>
        string.IsNullOrEmpty(context.Request.Headers.Authorization)
        && context.Request.Cookies.ContainsKey(SessionCookieName)
            ? SessionScheme
            : OpenIddictValidationAspNetCoreDefaults.AuthenticationScheme;

    private static Task Status(HttpResponse response, int status)
    {
        response.StatusCode = status;
        return Task.CompletedTask;
    }

    private static async Task ValidateSessionAsync(CookieValidatePrincipalContext context)
    {
        // First, so a request without the header changes nothing.
        if (string.IsNullOrEmpty(context.Request.Headers[CsrfHeader]))
        {
            context.RejectPrincipal();
            return;
        }

        var tokens = context.HttpContext.RequestServices.GetRequiredService<WebTokenClient>();
        var ticket = new AuthenticationTicket(context.Principal!, context.Properties, SessionScheme);
        var state = await tokens.EnsureFreshAsync(
            ticket, context.Options.TimeProvider!.GetUtcNow(), context.HttpContext.RequestAborted);
        if (state == SessionState.Valid)
        {
            context.HttpContext.RequestServices.GetRequiredService<WebSessionStore>()
                .Touch(WebSessionStore.KeyOf(context.Properties)!);
            return;
        }

        context.RejectPrincipal();
        if (state == SessionState.Ended)
        {
            await context.HttpContext.SignOutAsync(SessionScheme);
        }
    }

    private static void ConfigureOidc(
        OpenIdConnectOptions options, OAuthServerInfo server, AuthState state, OwnServerHandler backchannel)
    {
        options.SignInScheme = SessionScheme;
        options.ClientId = ClientId;
        options.ClientSecret = state.WebClientSecret
            ?? throw new InvalidOperationException($"The OAuth client {ClientId} is not configured as a confidential client.");

        // The server knows its own metadata, so it does not download it from itself.
        options.Configuration = new OpenIdConnectConfiguration
        {
            Issuer = server.Issuer.AbsoluteUri,
            AuthorizationEndpoint = new Uri(server.Issuer, AuthorizationEndpoints.AuthorizePath).AbsoluteUri,
            TokenEndpoint = new Uri(server.Issuer, AuthorizationEndpoints.TokenPath).AbsoluteUri,
        };
        options.Configuration.SigningKeys.Add(state.Keys.SigningKey);
        options.BackchannelHttpHandler = backchannel;

        options.CallbackPath = CallbackPath;
        // No sign-out requests from outside; /bff/logout is the only way to end a session.
        options.RemoteSignOutPath = PathString.Empty;
        options.SignedOutCallbackPath = PathString.Empty;

        options.ResponseType = OpenIdConnectResponseType.Code;
        // Not form_post: its self-submitting page needs an inline script, which the CSP blocks.
        options.ResponseMode = OpenIdConnectResponseMode.Query;
        options.UsePkce = true;
        options.SaveTokens = true;
        options.MapInboundClaims = false;
        options.GetClaimsFromUserInfoEndpoint = false;
        options.PushedAuthorizationBehavior = PushedAuthorizationBehavior.Disable;
        options.Scope.Clear();
        foreach (var scope in new[] { Scopes.OpenId, Scopes.Profile, Scopes.Email, Scopes.OfflineAccess, OAuthServerInfo.ApiScope })
        {
            options.Scope.Add(scope);
        }

        // The callback arrives at the end of a redirect chain from Google, which is cross-site.
        options.CorrelationCookie.SameSite = SameSiteMode.None;
        options.CorrelationCookie.SecurePolicy = CookieSecurePolicy.Always;
        options.NonceCookie.SameSite = SameSiteMode.None;
        options.NonceCookie.SecurePolicy = CookieSecurePolicy.Always;

        options.Events.OnRedirectToIdentityProvider = context =>
        {
            // The registered redirect URI, whatever address this request came to.
            context.ProtocolMessage.RedirectUri = server.ResolveRedirectUri(CallbackPath).AbsoluteUri;
            return Task.CompletedTask;
        };
        options.Events.OnTokenValidated = context =>
        {
            context.Principal = SessionPrincipal(context.Principal!, server);
            return Task.CompletedTask;
        };
        options.Events.OnTicketReceived = context => RemoveOldSessionAsync(context.HttpContext);
        options.Events.OnRemoteFailure = context =>
        {
            var denied = context.Request.Query[Parameters.Error] == Errors.AccessDenied;
            context.Response.Redirect(denied ? "/?signin=denied" : "/?signin=failed");
            context.HandleResponse();
            return Task.CompletedTask;
        };
    }

    /// <summary>
    /// Ends the old session if the browser sends its cookie, right before the new sign-in is stored.
    /// The cookie handler would otherwise put the new user into the old session, under a key that an
    /// old copy of the cookie also holds. Browsers normally do not send the strict cookie on this
    /// request; the new sign-in then gets a new key and the old session stays until its limits.
    /// </summary>
    private static async Task RemoveOldSessionAsync(HttpContext context)
    {
        var options = context.RequestServices
            .GetRequiredService<IOptionsMonitor<CookieAuthenticationOptions>>().Get(SessionScheme);
        if (options.CookieManager.GetRequestCookie(context, SessionCookieName) is { } cookie
            && options.TicketDataFormat.Unprotect(cookie)?.Principal.Claims.FirstOrDefault()?.Value is { } key)
        {
            await options.SessionStore!.RemoveAsync(key);
        }
    }

    /// <summary>
    /// The user of a web session, in the shape of an access token of the app API, so the same
    /// authorization policies and the rate limit per client apply to both.
    /// </summary>
    private static ClaimsPrincipal SessionPrincipal(ClaimsPrincipal idToken, OAuthServerInfo server)
    {
        var identity = new ClaimsIdentity(SessionScheme, Claims.Name, Claims.Role);
        identity.SetClaim(Claims.Subject, idToken.FindFirstValue(Claims.Subject))
            .SetClaim(Claims.ClientId, ClientId)
            .SetAudiences(server.ApiResource);
        return new ClaimsPrincipal(identity);
    }
}
