using System.Globalization;
using System.Net;
using System.Security.Claims;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.HttpLogging;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.AspNetCore.RateLimiting;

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

        services.AddRateLimiter(options => ConfigureRateLimiter(options, settings.RateLimit));

        return services;
    }

    /// <summary>
    /// Adds the middleware. Call first in the pipeline: everything after it sees the client's
    /// scheme and address. <see cref="UseSpundeeRateLimiting"/> runs before authentication
    /// (TREK-26): OpenIddict answers token, revocation and discovery requests, and the Google
    /// handler its callback, inside the authentication step. So the per-client limit does not
    /// see an identity yet; a second limiter after authentication is TREK-117.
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

        app.Use(static (context, next) =>
        {
            var headers = context.Response.Headers;
            headers.XContentTypeOptions = "nosniff";
            headers.XFrameOptions = "DENY";
            headers["Referrer-Policy"] = "no-referrer";
            return next(context);
        });
        app.UseHttpLogging();
        return app;
    }

    /// <summary>Adds the rate limiter (global limits plus the named policies).</summary>
    public static WebApplication UseSpundeeRateLimiting(this WebApplication app)
    {
        app.UseRateLimiter();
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

    private static void ConfigureRateLimiter(RateLimiterOptions options, RateLimitSettings limits)
    {
        var window = TimeSpan.FromSeconds(limits.WindowSeconds);

        var perIp = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            RateLimitPartition.GetFixedWindowLimiter(ClientAddress(context), _ => FixedWindow(limits.PermitsPerIp, window)));
        var perClient = PartitionedRateLimiter.Create<HttpContext, string>(context =>
            ClientIdentity(context) is { } identity
                ? RateLimitPartition.GetFixedWindowLimiter(identity, _ => FixedWindow(limits.PermitsPerClient, window))
                : RateLimitPartition.GetNoLimiter(string.Empty));
        options.GlobalLimiter = PartitionedRateLimiter.CreateChained(perIp, perClient);

        options.AddPolicy(RateLimitPolicies.SignIn, context =>
            RateLimitPartition.GetFixedWindowLimiter(ClientAddress(context), _ => FixedWindow(limits.SignInPermitsPerIp, window)));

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
