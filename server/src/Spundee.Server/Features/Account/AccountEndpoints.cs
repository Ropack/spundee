using System.Security.Claims;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Auth;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Features.Account;

/// <summary>The signed-in user, as the clients show it.</summary>
/// <param name="Id">The user id: the <c>sub</c> of the server's tokens.</param>
/// <param name="Name">Display name from Google at the last sign-in.</param>
/// <param name="Email">Verified Google e-mail address at the last sign-in.</param>
public sealed record CurrentUser(Guid Id, string? Name, string? Email);

/// <summary><c>GET /api/me</c>: who the access token belongs to.</summary>
internal static class AccountEndpoints
{
    public const string MePath = "/api/me";

    public static IEndpointRouteBuilder MapAccountEndpoints(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet(MePath, static async (ClaimsPrincipal principal, SpundeeDbContext db, CancellationToken ct) =>
            Guid.TryParse(principal.FindFirstValue(Claims.Subject), out var id)
                && await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == id, ct) is { } user
                    ? Results.Ok(new CurrentUser(user.Id, user.DisplayName, user.Email))
                    : Results.Unauthorized())
            .RequireAuthorization(OAuthServerInfo.ApiPolicy)
            .WithTags("Account")
            .WithName("GetCurrentUser")
            .WithSummary("The signed-in user. Requires an access token for the app API.")
            .Produces<CurrentUser>()
            .Produces(StatusCodes.Status401Unauthorized);
        return endpoints;
    }
}
