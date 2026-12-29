using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Spundee.Server.Data;

namespace Spundee.Server.Features.Health;

/// <summary>
/// <c>GET /health</c>: 200 when the server can open its database, 503 otherwise. The response
/// has no body, so it reveals nothing; it stays reachable without a token (ADR-0021).
/// </summary>
internal static class HealthEndpoints
{
    public const string Path = "/health";

    public static IServiceCollection AddHealthFeature(this IServiceCollection services)
    {
        services.AddHealthChecks().AddCheck<DatabaseHealthCheck>("database");
        return services;
    }

    public static IEndpointRouteBuilder MapHealthEndpoints(this IEndpointRouteBuilder endpoints)
    {
        // A plain minimal API endpoint (not MapHealthChecks), so the OpenAPI document and the
        // generated Dart client (TREK-111) include it.
        endpoints.MapGet(Path, static async (HealthCheckService health, CancellationToken ct) =>
            (await health.CheckHealthAsync(ct)).Status == HealthStatus.Unhealthy
                ? Results.StatusCode(StatusCodes.Status503ServiceUnavailable)
                : Results.Ok())
            // The only data-free endpoint open without a token (ADR-0021).
            .AllowAnonymous()
            .WithTags("Health")
            .WithName("GetHealth")
            .WithSummary("200 when the server can open its database, 503 otherwise.")
            .Produces(StatusCodes.Status200OK)
            .Produces(StatusCodes.Status503ServiceUnavailable);
        return endpoints;
    }
}

internal sealed class DatabaseHealthCheck(SpundeeDbContext db) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default) =>
        await db.Database.CanConnectAsync(cancellationToken)
            ? HealthCheckResult.Healthy()
            : HealthCheckResult.Unhealthy();
}
