namespace Spundee.Server.Auth;

/// <summary>
/// The issuer and the resources of this OAuth server, derived from <see cref="AuthSettings.Issuer"/>.
/// Each resource is its own token audience (ADR-0021): a token for <c>/mcp</c> never works on the
/// app API and the other way round.
/// </summary>
public sealed class OAuthServerInfo
{
    /// <summary>Scope that requests the app API resource (sync, attachments, web frontend reads).</summary>
    public const string ApiScope = "api";

    /// <summary>Scope that requests the MCP resource.</summary>
    public const string McpScope = "mcp";

    /// <summary>Authorization policy of the app API: a token whose audience is <see cref="ApiResource"/>.</summary>
    public const string ApiPolicy = "SpundeeApi";

    /// <summary>
    /// Authorization policy of endpoints with the owner's own data (investments): like
    /// <see cref="ApiPolicy"/>, and the user is the owner. The other allow-listed account gets 403.
    /// </summary>
    public const string OwnerPolicy = "SpundeeOwner";

    /// <summary>
    /// Authorization policy of <c>/mcp</c> (TREK-71): a token whose audience is
    /// <see cref="McpResource"/>, and the user is the owner. The other allow-listed account gets 403.
    /// </summary>
    public const string McpPolicy = "SpundeeMcp";

    /// <summary>Path of the MCP endpoint; its protected resource metadata (RFC 9728) is published.</summary>
    public const string McpPath = "/mcp";

    public const string ApiPath = "/api";

    public OAuthServerInfo(Uri issuer)
    {
        ArgumentNullException.ThrowIfNull(issuer);
        Issuer = issuer;
        ApiResource = new Uri(issuer, ApiPath).AbsoluteUri;
        McpResource = new Uri(issuer, McpPath).AbsoluteUri;
        McpResourceMetadata = new Uri(issuer, AuthorizationEndpoints.McpResourceMetadataPath).AbsoluteUri;
    }

    /// <summary>The issuer, an origin with a trailing slash (<c>https://host/</c>).</summary>
    public Uri Issuer { get; }

    /// <summary>Resource indicator and audience of the app API (<c>https://host/api</c>).</summary>
    public string ApiResource { get; }

    /// <summary>Resource indicator and audience of the MCP endpoint (<c>https://host/mcp</c>).</summary>
    public string McpResource { get; }

    /// <summary>URL of the protected resource metadata of <c>/mcp</c> (RFC 9728).</summary>
    public string McpResourceMetadata { get; }

    /// <summary>The resource of a scope, or null for a scope that is not a resource.</summary>
    public string? ResourceOfScope(string scope) => scope switch
    {
        ApiScope => ApiResource,
        McpScope => McpResource,
        _ => null,
    };

    /// <summary>
    /// Parses and checks <see cref="AuthSettings.Issuer"/>: an absolute origin without a path,
    /// query or fragment; HTTPS except for a loopback host (local development).
    /// </summary>
    public static OAuthServerInfo FromSettings(AuthSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        if (string.IsNullOrWhiteSpace(settings.Issuer))
        {
            throw new InvalidOperationException(
                $"{AuthSettings.SectionName}:Issuer is not set. Set it to the server's public origin, " +
                "for example https://pc.tailnet.ts.net; see server/README.md, Sign-in.");
        }

        if (!Uri.TryCreate(settings.Issuer, UriKind.Absolute, out var uri)
            || uri.AbsolutePath != "/"
            || !string.IsNullOrEmpty(uri.Query)
            || !string.IsNullOrEmpty(uri.Fragment)
            || !string.IsNullOrEmpty(uri.UserInfo)
            || !(uri.Scheme == Uri.UriSchemeHttps || (uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback)))
        {
            throw new InvalidOperationException(
                $"{AuthSettings.SectionName}:Issuer must be an https origin without a path, " +
                $"for example https://pc.tailnet.ts.net (got '{settings.Issuer}').");
        }

        return new OAuthServerInfo(new Uri(uri.GetLeftPart(UriPartial.Authority) + "/"));
    }

    /// <summary>Resolves a configured redirect URI: a path starting with '/' is relative to the issuer.</summary>
    public Uri ResolveRedirectUri(string value)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(value);
        if (value.StartsWith("//", StringComparison.Ordinal) || value.StartsWith("/\\", StringComparison.Ordinal))
        {
            // A scheme-relative reference would point at another host.
            throw new InvalidOperationException($"Redirect URI '{value}' must be a path or an absolute URI.");
        }

        return value.StartsWith('/') ? new Uri(Issuer, value) : new Uri(value, UriKind.Absolute);
    }
}
