using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Auth;

/// <summary>The signed-in user is the owner (<see cref="AuthSettings.OwnerGoogleSubject"/>).</summary>
internal sealed class OwnerRequirement : IAuthorizationRequirement;

/// <summary>Looks the user up on every request, so a changed owner setting never leaves an old answer in a token.</summary>
internal sealed class OwnerRequirementHandler(SpundeeDbContext db, SignInGate gate) : AuthorizationHandler<OwnerRequirement>
{
    protected override async Task HandleRequirementAsync(AuthorizationHandlerContext context, OwnerRequirement requirement)
    {
        if (Guid.TryParse(context.User.FindFirstValue(Claims.Subject), out var id)
            && await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == id) is { } user
            && gate.IsOwner(user.GoogleSubject))
        {
            context.Succeed(requirement);
        }
    }
}
