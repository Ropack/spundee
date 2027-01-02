using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Claims;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.HttpLogging;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.AspNetCore.RateLimiting;
using Spundee.Server.Auth;
using Spundee.Server.Web;

namespace Spundee.Server.Exposure;

/// <summary>
/// Hardening for the public tunnel (ADR-0021 exposure A, TREK-108): forwarded headers trusted
/// only from the loopback proxy, HSTS and security headers, request logging without query
/// strings, headers or bodies, and rate limiting per client address and per signed-in client.
/// Host filtering is the framework's own, driven by the <c>AllowedHosts</c> setting.
/// </summary>
/// <remarks>
/// Nothing here grants access because a request comes from loopback: every tunnelled request
/// does. The loopback address only decides whose forwarded headers are believed.
/// </remarks>
public static class ExposureSetup
{
    // Limited by path, not with RequireRateLimiting: the Google callback and the revocation
    // endpoint are not routed endpoints, the authentication step answers them.
    private static readonly PathString[] SignInPaths =
    [
        AuthorizationEndpoints.AuthorizePath,
        AuthorizationEndpoints.TokenPath,
        AuthorizationEndpoints.RevocationPath,
        AuthorizationEndpoints.GoogleCallbackPath,
        BffEndpoints.LoginPath,
        WebAuthSetup.CallbackPath,
    ];

    // Mantine and the chart library write style elements and attributes, so styles need
    // 'unsafe-inline' (ADR-0028). Scripts never do.
    internal const string ContentSecurityPolicy =
        "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; "
        + "connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";

    private const string PermissionsPolicy =
        "camera=(), display-capture=(), geolocation=(), microphone=(), payment=(), usb=()";

    private static readonly PathString[] PrivatePaths = [OAuthServerInfo.ApiPath, OAuthServerInfo.McpPath, "/bff"];

    public static IServiceCollection AddSpundeeExposure(this IServiceCollection services, IConfiguration configuration)
    {
        var settings = new ExposureSettings();
        configuration.GetSection(ExposureSettings.SectionName).Bind(settings);
        services.AddSingleton(settings);

        services.Configure<ForwardedHeadersOptions>(options => ConfigureForwardedHeaders(options, settings));

        services.AddHsts(options =>
        {
            options.MaxAge = TimeSpan.FromDays(365);
            options.IncludeSubDomains = false;
            options.Preload = false;
        });

        services.AddHttpLogging(options =>
        {
            // Path only: a query string can carry an OAuth code or state, headers carry tokens
            // and cookies, bodies carry financial data.
            options.LoggingFields = HttpLoggingFields.RequestMethod
                | HttpLoggingFields.RequestPath
                | HttpLoggingFields.ResponseStatusCode
                | HttpLoggingFields.Duration;
            options.CombineLogs = true;
        });
        services.AddHttpLoggingInterceptor<ClientIpLoggingInterceptor>();

        services.AddRateLimiter(options => ConfigureAddressLimiter(options, settings.RateLimit));

        return services;
    }

    /// <summary>
    /// Adds the middleware. Call first in the pipeline: everything after it sees the client's
    /// scheme and address.
    /// </summary>
    public static WebApplication UseSpundeeExposure(this WebApplication app)
    {
        app.UseForwardedHeaders();
        if (!app.Environment.IsDevelopment())
        {
            // Sent only on HTTPS requests (the tunnel's, after the forwarded scheme) and never
            // for localhost.
            app.UseHsts();
        }

        // Swagger UI has inline scripts. It exists in Development only; elsewhere the path is an
        // ordinary one and gets the policy.
        var swagger = app.Environment.IsDevelopment() ? new PathString("/swagger") : PathString.Empty;
        app.Use((context, next) =>
        {
            var headers = context.Response.Headers;
            headers.XContentTypeOptions = "nosniff";
            headers.XFrameOptions = "DENY";
            headers["Referrer-Policy"] = "no-referrer";
            headers["Permissions-Policy"] = PermissionsPolicy;
            if (!swagger.HasValue || !context.Request.Path.StartsWithSegments(swagger))
            {
                headers.ContentSecurityPolicy = ContentSecurityPolicy;
            }

            if (Array.Exists(PrivatePaths, path => context.Request.Path.StartsWithSegments(path)))
            {
                // Personal data stays out of every cache, the browser's own included.
                headers.CacheControl = "no-store";
            }

            return next(context);
        });
        app.UseHttpLogging();
        return app;
    }

    /// <summary>
    /// Adds the limits per client address: the general one and the strict one of the sign-in
    /// paths. Must run after the forwarded headers and before authentication: OpenIddict answers
    /// token, revocation and discovery requests, and the Google handler its callback, inside the
    /// authentication step.
    /// </summary>
    public static WebApplication UseSpundeeAddressRateLimiting(this WebApplication app)
    {
        app.UseRateLimiter();
        return app;
    }

    /// <summary>
    /// Adds the limit per signed-in subject and OAuth client. Must run after authorization, not
    /// only after authentication: there is no default authentication scheme, so it is the
    /// authorization policy that validates the access token and sets the user.
    /// </summary>
    public static WebApplication UseSpundeeClientRateLimiting(this WebApplication app)
    {
        var limits = app.Services.GetRequiredService<ExposureSettings>().RateLimit;
        var options = new RateLimiterOptions();
        ConfigureClientLimiter(options, limits);
        app.UseRateLimiter(options);
        return app;
    }

    internal static void ConfigureForwardedHeaders(ForwardedHeadersOptions options, ExposureSettings settings)
    {
        // X-Forwarded-Host is not read: Funnel and cloudflared pass the public name in Host
        // itself, and AllowedHosts checks that header.
        options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
        options.ForwardedForHeaderName = settings.ClientIpHeader;
        // Only the last hop, the one the tunnel appended; earlier entries come from the client.
        options.ForwardLimit = 1;
        options.KnownIPNetworks.Clear();
        options.KnownProxies.Clear();
        options.KnownIPNetworks.Add(System.Net.IPNetwork.Parse("127.0.0.0/8"));
        options.KnownProxies.Add(IPAddress.IPv6Loopback);
        foreach (var proxy in settings.KnownProxies)
        {
            options.KnownProxies.Add(IPAddress.Parse(proxy));
        }
    }

    private static void ConfigureAddressLimiter(RateLimiterOptions options, RateLimitSettings limits)
    {
        var window = TimeSpan.FromSeconds(limits.WindowSeconds);

        var perIp = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            RateLimitPartition.GetFixedWindowLimiter(ClientNetwork(context), _ => FixedWindow(limits.PermitsPerIp, window)));
        var signIn = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            IsSignInPath(context.Request.Path)
                ? RateLimitPartition.GetFixedWindowLimiter(ClientNetwork(context), _ => FixedWindow(limits.SignInPermitsPerIp, window))
                : RateLimitPartition.GetNoLimiter(string.Empty));
        options.GlobalLimiter = PartitionedRateLimiter.CreateChained(perIp, signIn);
        ConfigureRejection(options);
    }

    private static void ConfigureClientLimiter(RateLimiterOptions options, RateLimitSettings limits)
    {
        var window = TimeSpan.FromSeconds(limits.WindowSeconds);

        options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            ClientIdentity(context) is { } identity
                ? RateLimitPartition.GetFixedWindowLimiter(identity, _ => FixedWindow(limits.PermitsPerClient, window))
                : RateLimitPartition.GetNoLimiter(string.Empty));
        ConfigureRejection(options);
    }

    private static void ConfigureRejection(RateLimiterOptions options)
    {
        options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
        options.OnRejected = static (context, _) =>
        {
            if (context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var retryAfter))
            {
                context.HttpContext.Response.Headers.RetryAfter =
                    ((int)Math.Ceiling(retryAfter.TotalSeconds)).ToString(CultureInfo.InvariantCulture);
            }

            // Information, not Warning: a flood must not fill the Windows event log.
            var logger = context.HttpContext.RequestServices.GetRequiredService<ILoggerFactory>()
                .CreateLogger(typeof(ExposureSetup));
            if (logger.IsEnabled(LogLevel.Information))
            {
                logger.LogRateLimited(ClientAddress(context.HttpContext), context.HttpContext.Request.Path);
            }

            return ValueTask.CompletedTask;
        };
    }

    private static FixedWindowRateLimiterOptions FixedWindow(int permits, TimeSpan window) => new()
    {
        PermitLimit = permits,
        Window = window,
        QueueLimit = 0,
        AutoReplenishment = true,
    };

    /// <summary>The client address after the forwarded headers, or "unknown".</summary>
    internal static string ClientAddress(HttpContext context) =>
        context.Connection.RemoteIpAddress is { } address
            ? (address.IsIPv4MappedToIPv6 ? address.MapToIPv4() : address).ToString()
            : "unknown";

    /// <summary>
    /// The network a client is limited by: its IPv4 address, or the /64 of its IPv6 address,
    /// because one line usually has a whole /64 and could change addresses to escape a limit.
    /// </summary>
    internal static string ClientNetwork(HttpContext context)
    {
        if (context.Connection.RemoteIpAddress is not { AddressFamily: AddressFamily.InterNetworkV6, IsIPv4MappedToIPv6: false } address)
        {
            return ClientAddress(context);
        }

        var bytes = address.GetAddressBytes();
        bytes.AsSpan(8).Clear();
        return new IPAddress(bytes) + "/64";
    }

    /// <summary>
    /// True for a sign-in path in any spelling the server answers: any case, a trailing slash,
    /// and doubly encoded characters or dot segments. OpenIddict compares its endpoints with the
    /// request's <see cref="Uri"/>, which decodes those once more than <see cref="HttpRequest.Path"/>.
    /// </summary>
    internal static bool IsSignInPath(PathString path)
    {
        return Matches(path)
            || (Uri.TryCreate("http://localhost" + path.ToUriComponent(), UriKind.Absolute, out var uri)
                && Matches(new PathString(uri.AbsolutePath)));

        static bool Matches(PathString candidate) => Array.Exists(
            SignInPaths,
            signInPath => candidate.StartsWithSegments(signInPath, StringComparison.OrdinalIgnoreCase));
    }

    // The subject and the OAuth client of an authenticated request (OpenIddict puts the client
    // in "client_id"; "azp" is the OpenID Connect name for it).
    private static string? ClientIdentity(HttpContext context)
    {
        var user = context.User;
        if (user.Identity?.IsAuthenticated != true)
        {
            return null;
        }

        var subject = user.FindFirstValue("sub") ?? user.FindFirstValue(ClaimTypes.NameIdentifier) ?? string.Empty;
        var client = user.FindFirstValue("client_id") ?? user.FindFirstValue("azp") ?? string.Empty;
        return subject + "|" + client;
    }
}

/// <summary>Adds the client address (after the forwarded headers) to each request log entry.</summary>
internal sealed class ClientIpLoggingInterceptor : IHttpLoggingInterceptor
{
    public ValueTask OnRequestAsync(HttpLoggingInterceptorContext logContext)
    {
        logContext.AddParameter("ClientIp", ExposureSetup.ClientAddress(logContext.HttpContext));
        return ValueTask.CompletedTask;
    }

    public ValueTask OnResponseAsync(HttpLoggingInterceptorContext logContext) => ValueTask.CompletedTask;
}

internal static partial class ExposureLog
{
    [LoggerMessage(Level = LogLevel.Information, Message = "Rate limit reached for {ClientIp} on {Path}")]
    public static partial void LogRateLimited(this ILogger logger, string clientIp, PathString path);
}
