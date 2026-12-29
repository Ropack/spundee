using System.Security.Claims;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Auth;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Web;

/// <summary>The signed-in user, as the web frontend shows it.</summary>
/// <param name="IsOwner">True when the user may see the owner-only data (investments).</param>
internal sealed record WebUser(string? Name, string? Email, bool IsOwner);

/// <summary>
/// The frontend-specific endpoints (ADR-0023). They are not part of the OpenAPI document: no
/// other client uses them.
/// </summary>
internal static partial class BffEndpoints
{
    public const string LoginPath = "/bff/login";
    public const string LogoutPath = "/bff/logout";
    public const string UserPath = "/bff/user";

    // The session cookie only, not a bearer token.
    private static readonly AuthorizationPolicy SessionPolicy =
        new AuthorizationPolicyBuilder(WebAuthSetup.SessionScheme).RequireAuthenticatedUser().Build();

    public static IEndpointRouteBuilder MapBffEndpoints(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet(LoginPath, static (string? returnUrl) => Results.Challenge(
                new AuthenticationProperties { RedirectUri = LocalPathOrRoot(returnUrl) },
                [WebAuthSetup.OidcScheme]))
            .AllowAnonymous()
            .ExcludeFromDescription();

        endpoints.MapPost(LogoutPath, static async (HttpContext context, WebTokenClient tokens) =>
            {
                var session = await context.AuthenticateAsync(WebAuthSetup.SessionScheme);
                // The session first: a failed revocation must not keep it alive.
                await context.SignOutAsync(WebAuthSetup.SessionScheme);
                if (session.Properties is { } properties)
                {
                    await tokens.RevokeAsync(properties);
                }

                return Results.NoContent();
            })
            .RequireAuthorization(SessionPolicy)
            .ExcludeFromDescription();

        endpoints.MapGet(UserPath, static async (
                ClaimsPrincipal principal, SpundeeDbContext db, SignInGate gate, CancellationToken ct) =>
                Guid.TryParse(principal.FindFirstValue(Claims.Subject), out var id)
                && await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == id, ct) is { } user
                    ? Results.Ok(new WebUser(user.DisplayName, user.Email, gate.IsOwner(user.GoogleSubject)))
                    : Results.Unauthorized())
            .RequireAuthorization(SessionPolicy)
            .ExcludeFromDescription();
        return endpoints;
    }

    /// <summary>
    /// The page to show after the sign-in: a path of this site, or <c>/</c> for anything else. A
    /// browser reads <c>//host</c> and <c>/\host</c> as another site and drops tabs and line
    /// breaks inside a URL, so a backslash or a control character is refused anywhere. Characters
    /// outside ASCII are encoded, because a response header cannot hold them.
    /// </summary>
    internal static string LocalPathOrRoot(string? returnUrl) =>
        returnUrl is ['/', ..]
        && returnUrl is not ['/', '/', ..]
        && !returnUrl.Contains('\\', StringComparison.Ordinal)
        && !returnUrl.Any(char.IsControl)
            ? NonAscii().Replace(returnUrl, match => Uri.EscapeDataString(match.Value))
            : "/";

    [GeneratedRegex(@"[^\x00-\x7F]+")]
    private static partial Regex NonAscii();
}
