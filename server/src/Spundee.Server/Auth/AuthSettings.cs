namespace Spundee.Server.Auth;

/// <summary>
/// Sign-in and OAuth settings (ADR-0021, Accounts and authentication), bound from the
/// <c>Spundee:Auth</c> configuration section. The client list ships in <c>appsettings.json</c>;
/// the issuer, the Google client id and the allow-list are machine settings that never go into
/// the repository (the Windows service reads them from its environment, see server/README.md).
/// Secrets are not here: the Google client secret and the OAuth keys live in the secret store.
/// </summary>
public sealed class AuthSettings
{
    public const string SectionName = "Spundee:Auth";

    /// <summary>
    /// The server's public origin, for example <c>https://pc.tailnet.ts.net</c>. It is the OAuth
    /// issuer and the base of the resource identifiers (<c>/api</c>, <c>/mcp</c>). Changing it
    /// makes every client sign in again.
    /// </summary>
    public string? Issuer { get; set; }

    /// <summary>OAuth client id of the Google Cloud web application client (not a secret).</summary>
    public string? GoogleClientId { get; set; }

    /// <summary>
    /// Google account subjects (the stable <c>sub</c> claim, never the e-mail address) allowed to
    /// sign in: the owner and the partner.
    /// </summary>
    public IList<string> AllowedGoogleSubjects { get; } = [];

    /// <summary>
    /// The subject of the owner, one of <see cref="AllowedGoogleSubjects"/>. Only this account
    /// may see the owner's own data (investments). Not set: nobody may.
    /// </summary>
    public string? OwnerGoogleSubject { get; set; }

    /// <summary>The pre-registered OAuth clients by client id. There is no dynamic registration.</summary>
    public IDictionary<string, OAuthClientSettings> Clients { get; } =
        new Dictionary<string, OAuthClientSettings>(StringComparer.Ordinal);

    /// <summary>Lifetime of access tokens. Short, because a stolen token works from anywhere.</summary>
    public TimeSpan AccessTokenLifetime { get; set; } = TimeSpan.FromMinutes(15);

    /// <summary>
    /// Lifetime of a refresh token. Refresh tokens rotate on every use, and the lifetime slides,
    /// so a device that refreshes at least this often stays signed in.
    /// </summary>
    public TimeSpan RefreshTokenLifetime { get; set; } = TimeSpan.FromDays(30);

    /// <summary>
    /// How long a redeemed refresh token can still be used, so a client whose refresh response
    /// was lost can retry. Used again after this, it revokes the whole token chain (reuse
    /// detection). OpenIddict's default, set explicitly.
    /// </summary>
    public TimeSpan RefreshTokenReuseLeeway { get; set; } = TimeSpan.FromSeconds(30);
}

/// <summary>One pre-registered OAuth client.</summary>
public sealed class OAuthClientSettings
{
    public string? DisplayName { get; set; }

    /// <summary>
    /// True for a confidential client (the server's own web BFF). Its client secret is generated
    /// by the server and kept in the secret store; every other client is public and relies on PKCE.
    /// </summary>
    public bool Confidential { get; set; }

    /// <summary>Resources the client may get tokens for: <c>api</c> and/or <c>mcp</c>.</summary>
    public IList<string> Resources { get; } = [];

    /// <summary>
    /// Exact redirect URIs. A path starting with <c>/</c> is resolved against the issuer. For a
    /// loopback address (<c>http://127.0.0.1</c>, <c>http://[::1]</c>) any port is accepted, as
    /// RFC 8252 requires for native apps.
    /// </summary>
    public IList<string> RedirectUris { get; } = [];

    /// <summary>Redirect URIs after sign-out, resolved like <see cref="RedirectUris"/>.</summary>
    public IList<string> PostLogoutRedirectUris { get; } = [];
}
