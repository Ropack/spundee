using System.ComponentModel;
using System.Security.Claims;
using Microsoft.EntityFrameworkCore;
using ModelContextProtocol;
using ModelContextProtocol.Server;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Mcp;

/// <summary>What <c>connection_status</c> answers.</summary>
/// <param name="SignedInAs">Google display name of the owner at the last sign-in.</param>
/// <param name="LedgerAvailable">Whether this connector can read or write transactions.</param>
public sealed record ConnectionStatus(
    [property: Description("Display name of the signed-in owner")] string? SignedInAs,
    [property: Description("Whether transactions can be read or written through this connector")] bool LedgerAvailable);

/// <summary>Lets the owner check the connector before it can reach any ledger data.</summary>
[McpServerToolType]
internal sealed class ConnectionTools
{
    public const string StatusTool = "connection_status";

    [McpServerTool(
        Name = StatusTool,
        Title = "Check the connection",
        ReadOnly = true,
        Destructive = false,
        Idempotent = true,
        OpenWorld = false,
        UseStructuredContent = true)]
    [Description("Shows who is signed in to Spundee and whether the ledger is available. Reads no transactions.")]
    public static async Task<ConnectionStatus> GetStatusAsync(
        ClaimsPrincipal principal, SpundeeDbContext db, CancellationToken cancellationToken)
    {
        // The policy of /mcp has found this user already.
        var id = Guid.Parse(principal.FindFirstValue(Claims.Subject)
            ?? throw new McpException("The access token names no user."));
        var name = await db.Users.Where(u => u.Id == id).Select(u => u.DisplayName).SingleAsync(cancellationToken);
        return new ConnectionStatus(name, LedgerAvailable: false);
    }
}
