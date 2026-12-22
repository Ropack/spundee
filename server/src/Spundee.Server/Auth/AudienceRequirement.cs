using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Authorization.Policy;
using OpenIddict.Abstractions;
using OpenIddict.Validation.AspNetCore;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Auth;

/// <summary>The access token must name this resource as its audience (ADR-0021: one audience per resource).</summary>
internal sealed class AudienceRequirement(string audience)
    : AuthorizationHandler<AudienceRequirement>, IAuthorizationRequirement
{
    public string Audience { get; } = audience;

    protected override Task HandleRequirementAsync(AuthorizationHandlerContext context, AudienceRequirement requirement)
    {
        if (context.User.HasAudience(requirement.Audience))
        {
            context.Succeed(requirement);
        }

        return Task.CompletedTask;
    }
}

/// <summary>
/// Answers a token for another resource with 401 <c>invalid_token</c> (RFC 6750), as for any other
/// token that is not valid here, instead of the default 403: the client must get a new token.
/// </summary>
internal sealed class AudienceChallengeResultHandler : IAuthorizationMiddlewareResultHandler
{
    private readonly AuthorizationMiddlewareResultHandler fallback = new();

    public Task HandleAsync(
        RequestDelegate next,
        HttpContext context,
        AuthorizationPolicy policy,
        PolicyAuthorizationResult authorizeResult)
    {
        ArgumentNullException.ThrowIfNull(context);
        ArgumentNullException.ThrowIfNull(authorizeResult);
        if (authorizeResult.Forbidden
            && authorizeResult.AuthorizationFailure?.FailedRequirements.OfType<AudienceRequirement>().Any() == true)
        {
            return context.ChallengeAsync(
                OpenIddictValidationAspNetCoreDefaults.AuthenticationScheme,
                new AuthenticationProperties(new Dictionary<string, string?>
                {
                    [OpenIddictValidationAspNetCoreConstants.Properties.Error] = Errors.InvalidToken,
                    [OpenIddictValidationAspNetCoreConstants.Properties.ErrorDescription] =
                        "The access token is not valid for this resource.",
                }));
        }

        return fallback.HandleAsync(next, context, policy, authorizeResult);
    }
}
