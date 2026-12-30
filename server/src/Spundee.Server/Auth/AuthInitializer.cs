using System.Security.Cryptography;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using OpenIddict.Abstractions;
using Spundee.Server.Secrets;
using Spundee.Server.Web;

namespace Spundee.Server.Auth;

/// <summary>
/// Runs at start, after the database migration and before the server takes requests:
/// loads (or creates once) the token keys in the secret store, reads the Google client secret,
/// and makes the OpenIddict client registrations match the configured client list exactly.
/// </summary>
internal sealed partial class AuthInitializer(
    IServiceScopeFactory scopeFactory,
    AuthState state,
    OAuthServerInfo server,
    IOptions<AuthSettings> options,
    SignInGate gate,
    ILogger<AuthInitializer> logger) : IHostedService
{
    /// <summary>Secret store name of the token signing key (PKCS#8 PEM, created by the server).</summary>
    public const string SigningKeySecret = "oauth.signing-key";

    /// <summary>Secret store name of the token encryption key (PKCS#8 PEM, created by the server).</summary>
    public const string EncryptionKeySecret = "oauth.encryption-key";

    /// <summary>Secret store name of the Google OAuth client secret (set by the owner).</summary>
    public const string GoogleClientSecretName = "google.client-secret";

    /// <summary>Secret store name of a confidential client's secret (created by the server).</summary>
    public static string ClientSecretName(string clientId) => $"oauth.client-secret.{clientId}";

    private const int RsaKeySize = 3072;

    public async Task StartAsync(CancellationToken cancellationToken)
    {
        var settings = options.Value;
        await using var scope = scopeFactory.CreateAsyncScope();
        var secrets = scope.ServiceProvider.GetRequiredService<ISecretStore>();

        var keys = new OAuthKeys(
            await LoadOrCreateKeyAsync(secrets, SigningKeySecret, cancellationToken),
            await LoadOrCreateKeyAsync(secrets, EncryptionKeySecret, cancellationToken));
        state.Load(keys, await secrets.GetAsync(GoogleClientSecretName, cancellationToken));

        var applications = scope.ServiceProvider.GetRequiredService<IOpenIddictApplicationManager>();
        await SyncClientsAsync(settings, secrets, applications, cancellationToken);

        if (!gate.IsGoogleConfigured)
        {
            LogGoogleNotConfigured();
        }

        if (settings.AllowedGoogleSubjects.All(string.IsNullOrWhiteSpace))
        {
            LogAllowListEmpty();
        }
        else if (!gate.HasOwner)
        {
            LogNoOwner();
        }
    }

    public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    private static async Task<RsaSecurityKey> LoadOrCreateKeyAsync(
        ISecretStore secrets,
        string name,
        CancellationToken cancellationToken)
    {
        var pem = await secrets.GetAsync(name, cancellationToken);
        if (pem is null)
        {
            using var created = RSA.Create(RsaKeySize);
            pem = created.ExportPkcs8PrivateKeyPem();
            await secrets.SetAsync(name, System.Text.Encoding.UTF8.GetBytes(pem), cancellationToken);
        }

        var rsa = RSA.Create();
        rsa.ImportFromPem(pem);
        // A stable key id (RFC 7638 style thumbprint of the public key) for the JWKS document.
        var keyId = Base64UrlEncoder.Encode(SHA256.HashData(rsa.ExportSubjectPublicKeyInfo()));
        return new RsaSecurityKey(rsa) { KeyId = keyId };
    }

    private async Task SyncClientsAsync(
        AuthSettings settings,
        ISecretStore secrets,
        IOpenIddictApplicationManager applications,
        CancellationToken cancellationToken)
    {
        var configured = new HashSet<string>(StringComparer.Ordinal);
        foreach (var (clientId, client) in settings.Clients)
        {
            configured.Add(clientId);
            string? clientSecret = null;
            if (client.Confidential)
            {
                clientSecret = await LoadOrCreateClientSecretAsync(secrets, clientId, cancellationToken);
                if (clientId == WebAuthSetup.ClientId)
                {
                    state.LoadWebClient(clientSecret);
                }
            }

            var descriptor = OAuthClients.Describe(clientId, client, server, clientSecret);
            var existing = await applications.FindByClientIdAsync(clientId, cancellationToken);
            if (existing is null)
            {
                await applications.CreateAsync(descriptor, cancellationToken);
            }
            else
            {
                await applications.UpdateAsync(existing, descriptor, cancellationToken);
            }
        }

        // A client removed from the configuration loses its registration, and with it every
        // authorization and token issued to it.
        var stale = new List<object>();
        await foreach (var application in applications.ListAsync(count: null, offset: null, cancellationToken))
        {
            var clientId = await applications.GetClientIdAsync(application, cancellationToken);
            if (clientId is null || !configured.Contains(clientId))
            {
                stale.Add(application);
            }
        }

        foreach (var application in stale)
        {
            LogClientRemoved(await applications.GetClientIdAsync(application, cancellationToken) ?? "(none)");
            await applications.DeleteAsync(application, cancellationToken);
        }
    }

    private static async Task<string> LoadOrCreateClientSecretAsync(
        ISecretStore secrets,
        string clientId,
        CancellationToken cancellationToken)
    {
        var name = ClientSecretName(clientId);
        var secret = await secrets.GetAsync(name, cancellationToken);
        if (secret is null)
        {
            secret = Base64UrlEncoder.Encode(RandomNumberGenerator.GetBytes(32));
            await secrets.SetAsync(name, System.Text.Encoding.UTF8.GetBytes(secret), cancellationToken);
        }

        return secret;
    }

    [LoggerMessage(Level = LogLevel.Warning, Message =
        "Google sign-in is not configured (Spundee:Auth:GoogleClientId or the secret google.client-secret is missing); every sign-in is refused. See server/README.md, Sign-in.")]
    private partial void LogGoogleNotConfigured();

    [LoggerMessage(Level = LogLevel.Warning, Message =
        "The sign-in allow-list (Spundee:Auth:AllowedGoogleSubjects) is empty; every sign-in is refused.")]
    private partial void LogAllowListEmpty();

    [LoggerMessage(Level = LogLevel.Warning, Message =
        "No owner is set (Spundee:Auth:OwnerGoogleSubject, one of the allowed subjects); nobody can see the investment data. See server/README.md, Sign-in.")]
    private partial void LogNoOwner();

    [LoggerMessage(Level = LogLevel.Warning, Message = "OAuth client {ClientId} is no longer configured; its registration and tokens were removed.")]
    private partial void LogClientRemoved(string clientId);
}
