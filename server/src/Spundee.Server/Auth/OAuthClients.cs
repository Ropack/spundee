using OpenIddict.Abstractions;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Auth;

/// <summary>Turns a configured client into an OpenIddict registration, checking it on the way.</summary>
internal static class OAuthClients
{
    public static OpenIddictApplicationDescriptor Describe(
        string clientId,
        OAuthClientSettings client,
        OAuthServerInfo server,
        string? clientSecret)
    {
        ArgumentNullException.ThrowIfNull(client);
        if (string.IsNullOrWhiteSpace(clientId))
        {
            throw new InvalidOperationException("An OAuth client needs a client id.");
        }

        if (client.Confidential != (clientSecret is not null))
        {
            throw new InvalidOperationException($"OAuth client {clientId}: a confidential client needs a secret, a public one none.");
        }

        var descriptor = new OpenIddictApplicationDescriptor
        {
            ClientId = clientId,
            ClientSecret = clientSecret,
            ClientType = client.Confidential ? ClientTypes.Confidential : ClientTypes.Public,
            // First-party clients of a two-user server: no consent screen.
            ConsentType = ConsentTypes.Implicit,
            DisplayName = string.IsNullOrWhiteSpace(client.DisplayName) ? clientId : client.DisplayName,
        };

        descriptor.Permissions.UnionWith(
        [
            Permissions.Endpoints.Authorization,
            Permissions.Endpoints.Token,
            Permissions.Endpoints.Revocation,
            Permissions.GrantTypes.AuthorizationCode,
            Permissions.GrantTypes.RefreshToken,
            Permissions.ResponseTypes.Code,
            Permissions.Scopes.Profile,
            Permissions.Scopes.Email,
        ]);

        var resources = client.Resources.Where(r => !string.IsNullOrWhiteSpace(r)).ToList();
        if (resources.Count == 0)
        {
            throw new InvalidOperationException($"OAuth client {clientId}: list at least one resource (api or mcp).");
        }

        foreach (var scope in resources)
        {
            var resource = server.ResourceOfScope(scope) ?? throw new InvalidOperationException(
                $"OAuth client {clientId}: unknown resource '{scope}' (use api or mcp).");
            descriptor.Permissions.Add(Permissions.Prefixes.Scope + scope);
            descriptor.Permissions.Add(Permissions.Prefixes.Resource + resource);
        }

        // PKCE (S256, the only method the server offers) for every client, confidential ones too.
        descriptor.Requirements.Add(Requirements.Features.ProofKeyForCodeExchange);

        if (client.RedirectUris.All(string.IsNullOrWhiteSpace))
        {
            throw new InvalidOperationException($"OAuth client {clientId}: list at least one redirect URI.");
        }

        foreach (var value in client.RedirectUris.Where(v => !string.IsNullOrWhiteSpace(v)))
        {
            descriptor.RedirectUris.Add(CheckRedirectUri(clientId, server.ResolveRedirectUri(value)));
        }

        foreach (var value in client.PostLogoutRedirectUris.Where(v => !string.IsNullOrWhiteSpace(v)))
        {
            descriptor.PostLogoutRedirectUris.Add(CheckRedirectUri(clientId, server.ResolveRedirectUri(value)));
        }

        return descriptor;
    }

    // https anywhere, http only on a loopback address (native apps, RFC 8252 section 7.3), or a
    // private-use scheme with a dot (reverse domain name, RFC 8252 section 7.1) for mobile apps.
    private static Uri CheckRedirectUri(string clientId, Uri uri)
    {
        var allowed = uri.Scheme == Uri.UriSchemeHttps
            || (uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback)
            || (uri.Scheme.Contains('.', StringComparison.Ordinal) && uri.Scheme != Uri.UriSchemeHttp);
        if (!allowed || !string.IsNullOrEmpty(uri.Fragment))
        {
            throw new InvalidOperationException(
                $"OAuth client {clientId}: redirect URI '{uri}' must use https, http on a loopback address, " +
                "or a reverse domain name scheme, and have no fragment.");
        }

        return uri;
    }
}
