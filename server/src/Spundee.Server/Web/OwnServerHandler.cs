using System.Net;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Spundee.Server.Auth;
using Spundee.Server.Exposure;

namespace Spundee.Server.Web;

/// <summary>
/// Sends the web frontend's token and revocation requests to this server's own OAuth endpoints,
/// over the loopback address it listens on instead of out through the tunnel and back.
/// </summary>
/// <remarks>
/// Each request names the address of the user it is made for, in the same header the tunnel uses.
/// So it counts against that user's sign-in limit: web users do not share one budget, and
/// loopback needs no exemption, which every tunnelled request would get too.
/// </remarks>
internal sealed class OwnServerHandler(
    OwnServerTransport transport,
    OAuthServerInfo server,
    ExposureSettings exposure,
    IHttpContextAccessor httpContext) : DelegatingHandler(transport.Handler)
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(request);
        if (request.RequestUri is not { } uri || !server.Issuer.IsBaseOf(uri))
        {
            throw new InvalidOperationException("Only requests to this server may use this handler.");
        }

        request.Headers.Host = server.Issuer.Authority;
        request.Headers.Add("X-Forwarded-Proto", server.Issuer.Scheme);
        if (httpContext.HttpContext is { Connection.RemoteIpAddress: not null } context)
        {
            request.Headers.Add(exposure.ClientIpHeader, ExposureSetup.ClientAddress(context));
        }

        request.RequestUri = new Uri(transport.Address(), uri.PathAndQuery);
        return base.SendAsync(request, cancellationToken);
    }
}

/// <summary>How to reach this server from inside: a connection handler and the address it listens on.</summary>
internal sealed record OwnServerTransport(HttpMessageHandler Handler, Func<Uri> Address)
{
    public static OwnServerTransport Loopback(IServer server) => new(
        new SocketsHttpHandler { UseProxy = false, UseCookies = false, AllowAutoRedirect = false },
        () => LoopbackAddress(server.Features.Get<IServerAddressesFeature>()?.Addresses ?? []));

    /// <summary>
    /// The loopback form of the first plain HTTP address. Wildcard addresses
    /// (<c>http://+:8080</c> in the container) also listen on loopback.
    /// </summary>
    internal static Uri LoopbackAddress(IEnumerable<string> addresses)
    {
        foreach (var address in addresses.Select(BindingAddress.Parse).Where(a => a.Scheme == Uri.UriSchemeHttp))
        {
            var host = address.Host.Trim('[', ']');
            if (!IPAddress.TryParse(host, out var ip))
            {
                // "localhost" or a wildcard such as "+".
                return new Uri($"http://localhost:{address.Port}/");
            }

            var target = ip.Equals(IPAddress.Any) || ip.Equals(IPAddress.IPv6Any) ? IPAddress.Loopback : ip;
            if (IPAddress.IsLoopback(target))
            {
                return new UriBuilder(Uri.UriSchemeHttp, target.ToString(), address.Port).Uri;
            }
        }

        throw new InvalidOperationException("The server listens on no loopback HTTP address, which the web sign-in needs.");
    }
}
