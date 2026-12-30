using Microsoft.IdentityModel.Tokens;

namespace Spundee.Server.Auth;

/// <summary>
/// Key material and secrets the sign-in needs, read from the secret store once at start by
/// <see cref="AuthInitializer"/> (before the server takes requests). Setting the Google client
/// secret later therefore needs a restart of the server.
/// </summary>
internal sealed class AuthState
{
    private OAuthKeys? keys;

    /// <summary>The token signing and encryption keys.</summary>
    public OAuthKeys Keys => keys ?? throw new InvalidOperationException(
        "The OAuth keys are not loaded yet: the auth initializer has not run.");

    /// <summary>The Google client secret, or null when the owner has not set it.</summary>
    public string? GoogleClientSecret { get; private set; }

    /// <summary>The client secret of the web frontend's OAuth client, or null when that client is not configured.</summary>
    public string? WebClientSecret { get; private set; }

    public void LoadWebClient(string clientSecret) => WebClientSecret = clientSecret;

    public void Load(OAuthKeys oauthKeys, string? googleClientSecret)
    {
        keys = oauthKeys;
        GoogleClientSecret = string.IsNullOrWhiteSpace(googleClientSecret) ? null : googleClientSecret;
    }
}

/// <summary>The RSA keys that sign (RS256) and encrypt (RSA-OAEP) the tokens the server issues.</summary>
internal sealed record OAuthKeys(RsaSecurityKey SigningKey, RsaSecurityKey EncryptionKey);
