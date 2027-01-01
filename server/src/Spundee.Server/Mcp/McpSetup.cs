using System.Reflection;
using ModelContextProtocol.Protocol;
using Spundee.Server.Auth;

namespace Spundee.Server.Mcp;

/// <summary>
/// The MCP endpoint <c>/mcp</c> (ADR-0029, TREK-71) for the owner's Claude chats: Streamable HTTP
/// without sessions, open to the owner's MCP token only (<see cref="OAuthServerInfo.McpPolicy"/>).
/// It has no tool that reads or writes the ledger yet.
/// </summary>
internal static class McpSetup
{
    private const string Instructions =
        "Spundee is the personal spending tracker of the signed-in owner. This connector is being built: it can "
        + "only report its connection status. It cannot read or write transactions yet, so never tell the user "
        + "that a transaction was recorded.";

    public static IServiceCollection AddSpundeeMcp(this IServiceCollection services)
    {
        services.AddMcpServer(options =>
            {
                options.ServerInfo = new Implementation
                {
                    Name = "spundee",
                    Title = "Spundee",
                    Version = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "0.0.0",
                };
                options.ServerInstructions = Instructions;
            })
            // Every request stands alone and brings its own token: nothing to keep between requests.
            .WithHttpTransport(options => options.Stateless = true)
            .WithTools<ConnectionTools>();
        return services;
    }

    public static IEndpointRouteBuilder MapSpundeeMcp(this IEndpointRouteBuilder endpoints)
    {
        var server = endpoints.ServiceProvider.GetRequiredService<OAuthServerInfo>();
        var group = endpoints.MapGroup(OAuthServerInfo.McpPath)
            .RequireAuthorization(OAuthServerInfo.McpPolicy)
            .ExcludeFromDescription();
        group.MapMcp();

        // Without sessions there is no stream to open and no session to delete. Mapped here so that
        // these get the 401 of the MCP endpoint, not the one of an unknown path.
        group.MapMethods(string.Empty, [HttpMethods.Get, HttpMethods.Delete], static (HttpContext context) =>
        {
            context.Response.Headers.Allow = HttpMethods.Post;
            return Results.StatusCode(StatusCodes.Status405MethodNotAllowed);
        });

        // The MCP transport requires the check. Claude calls from its servers, without an Origin.
        ((IEndpointConventionBuilder)group).Add(endpoint =>
        {
            var next = endpoint.RequestDelegate!;
            endpoint.RequestDelegate = context =>
            {
                if (IsAllowedOrigin(context.Request, server))
                {
                    return next(context);
                }

                context.Response.StatusCode = StatusCodes.Status403Forbidden;
                return Task.CompletedTask;
            };
        });
        return endpoints;
    }

    private static bool IsAllowedOrigin(HttpRequest request, OAuthServerInfo server)
    {
        var origin = request.Headers.Origin;
        return origin.Count == 0
            || (origin.Count == 1
                && string.Equals(origin[0], server.Issuer.GetLeftPart(UriPartial.Authority), StringComparison.OrdinalIgnoreCase));
    }
}
