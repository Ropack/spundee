using System.Net;
using Microsoft.Extensions.Options;
using OpenIddict.Abstractions;
using OpenIddict.Core;

namespace Spundee.Server.Auth;

/// <summary>
/// OpenIddict's application manager with one change: a redirect URI on a loopback address is
/// accepted on any port when the client registered it without a port. Native apps (the Windows
/// app, the CLI, Claude Code) listen on a port the operating system picks, and RFC 8252 section
/// 7.3 requires the server to allow any port there. Scheme, host, path and query still match exactly.
/// </summary>
internal sealed class LoopbackRedirectApplicationManager<TApplication>(
    IOpenIddictApplicationCache<TApplication> cache,
    ILogger<OpenIddictApplicationManager<TApplication>> logger,
    IOptionsMonitor<OpenIddictCoreOptions> options,
    IOpenIddictApplicationStore<TApplication> store)
    : OpenIddictApplicationManager<TApplication>(cache, logger, options, store)
    where TApplication : class
{
    public override async ValueTask<bool> ValidateRedirectUriAsync(
        TApplication application,
        string uri,
        CancellationToken cancellationToken = default)
    {
        if (await base.ValidateRedirectUriAsync(application, uri, cancellationToken))
        {
            return true;
        }

        if (!Uri.TryCreate(uri, UriKind.Absolute, out var requested) || !IsLoopback(requested) || requested.IsDefaultPort)
        {
            return false;
        }

        var withoutPort = new UriBuilder(requested) { Port = -1 }.Uri.AbsoluteUri;
        foreach (var registered in await GetRedirectUrisAsync(application, cancellationToken))
        {
            if (Uri.TryCreate(registered, UriKind.Absolute, out var candidate)
                && IsLoopback(candidate)
                && candidate.IsDefaultPort
                && string.Equals(candidate.AbsoluteUri, withoutPort, StringComparison.Ordinal))
            {
                return true;
            }
        }

        return false;
    }

    // Plain http to 127.0.0.1, [::1] or localhost (Claude Code uses localhost), without user info
    // or fragment.
    internal static bool IsLoopback(Uri uri) =>
        uri.Scheme == Uri.UriSchemeHttp
        && string.IsNullOrEmpty(uri.UserInfo)
        && string.IsNullOrEmpty(uri.Fragment)
        && (string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase)
            || (IPAddress.TryParse(uri.Host.Trim('[', ']'), out var address) && IPAddress.IsLoopback(address)));
}
