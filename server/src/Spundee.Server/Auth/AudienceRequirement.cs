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
/// On <c>/mcp</c> every 401 also names the protected resource metadata and the scope, which is how
/// an MCP client finds the sign-in (RFC 9728 section 5.1, MCP authorization).
/// </summary>
internal sealed class AudienceChallengeResultHandler(OAuthServerInfo server) : IAuthorizationMiddlewareResultHandler
{
    private readonly AuthorizationMiddlewareResultHandler fallback = new();

    public Task HandleAsync(
        RequestDelegate next,
        HttpContext context,
        AuthorizationPolicy policy,
        PolicyAuthorizationResult authorizeResult)
    {
        ArgumentNullException.ThrowIfNull(context);
        ArgumentNullException.ThrowIfNull(policy);
        var wrongAudience = authorizeResult.Forbidden
            && authorizeResult.AuthorizationFailure?.FailedRequirements.OfType<AudienceRequirement>().Any() == true;
        var mcp = policy.Requirements.OfType<AudienceRequirement>().Any(r => r.Audience == server.McpResource);
        if (!wrongAudience && !(mcp && authorizeResult.Challenged))
        {
            return fallback.HandleAsync(next, context, policy, authorizeResult);
        }

        var properties = new AuthenticationProperties();
        if (wrongAudience)
        {
            properties.Items[OpenIddictValidationAspNetCoreConstants.Properties.Error] = Errors.InvalidToken;
            properties.Items[OpenIddictValidationAspNetCoreConstants.Properties.ErrorDescription] =
                "The access token is not valid for this resource.";
        }

        if (mcp)
        {
            properties.Items[OpenIddictValidationAspNetCoreConstants.Properties.Scope] = OAuthServerInfo.McpScope;
            // OpenIddict adds the parameters it does not know to the WWW-Authenticate header.
            properties.Parameters["resource_metadata"] = server.McpResourceMetadata;
        }

        return context.ChallengeAsync(OpenIddictValidationAspNetCoreDefaults.AuthenticationScheme, properties);
    }
}
