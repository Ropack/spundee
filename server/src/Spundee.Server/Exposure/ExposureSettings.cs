namespace Spundee.Server.Exposure;

/// <summary>
/// Settings for running behind the public tunnel (ADR-0021, <i>Exposure</i>): which forwarded
/// header carries the client address, which proxies are trusted and the rate limits.
/// Section <c>Spundee:Exposure</c>.
/// </summary>
public sealed class ExposureSettings
{
    public const string SectionName = "Spundee:Exposure";

    /// <summary>Header of the client address set by Tailscale Funnel (and by cloudflared).</summary>
    public const string ForwardedForHeader = "X-Forwarded-For";

    /// <summary>Header of the client address set by Cloudflare.</summary>
    public const string CloudflareClientIpHeader = "CF-Connecting-IP";

    /// <summary>
    /// Header the client address is read from: <see cref="ForwardedForHeader"/> (default, Funnel)
    /// or <see cref="CloudflareClientIpHeader"/> (Cloudflare Tunnel). Only requests from a trusted
    /// proxy may set it.
    /// </summary>
    public string ClientIpHeader { get; set; } = ForwardedForHeader;

    /// <summary>
    /// Proxies trusted besides loopback, as IP addresses (for example the Docker bridge gateway
    /// when the server runs in a container). Empty on the PC: the tunnel connects from loopback.
    /// </summary>
    public IList<string> KnownProxies { get; } = [];

    public RateLimitSettings RateLimit { get; set; } = new();
}

/// <summary>Fixed-window rate limits. Section <c>Spundee:Exposure:RateLimit</c>.</summary>
public sealed class RateLimitSettings
{
    /// <summary>Length of one window in seconds.</summary>
    public int WindowSeconds { get; set; } = 60;

    /// <summary>Requests per window from one client address, for every request.</summary>
    public int PermitsPerIp { get; set; } = 300;

    /// <summary>
    /// Requests per window from one signed-in identity (subject and OAuth client), for every
    /// request. Inactive for now: the rate limiter runs before authentication (TREK-26), so it
    /// sees no identity; a second limiter after authentication is TREK-117.
    /// </summary>
    public int PermitsPerClient { get; set; } = 300;

    /// <summary>
    /// Requests per window from one client address to endpoints with the
    /// <see cref="RateLimitPolicies.SignIn"/> policy (sign-in and token endpoints).
    /// </summary>
    public int SignInPermitsPerIp { get; set; } = 10;
}

/// <summary>Named rate limiting policies for <c>RequireRateLimiting</c>.</summary>
public static class RateLimitPolicies
{
    /// <summary>Strict per-address limit for sign-in, authorize and token endpoints (TREK-26).</summary>
    public const string SignIn = "sign-in";
}
