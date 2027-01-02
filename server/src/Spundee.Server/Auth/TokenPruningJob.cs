using System.Data.Common;
using Microsoft.Extensions.Options;
using OpenIddict.Abstractions;
using Quartz;

namespace Spundee.Server.Auth;

/// <summary>
/// Removes token and authorization rows that nothing uses any more (TREK-119). Runs daily, and
/// once shortly after the server starts to catch up a day the PC was off.
/// </summary>
/// <remarks>
/// OpenIddict's threshold is a creation date, not an expiry date. It removes rows created before
/// it that are also unusable: tokens that are redeemed, revoked, expired or belong to a revoked
/// authorization, then authorizations that are revoked or ad-hoc and have no token left. The
/// threshold lies one refresh token lifetime plus <see cref="Retention"/> in the past, so a
/// redeemed refresh token stays as long as it could be presented again (reuse detection).
/// </remarks>
[DisallowConcurrentExecution]
internal sealed partial class TokenPruningJob(
    IOpenIddictTokenManager tokens,
    IOpenIddictAuthorizationManager authorizations,
    IOptions<AuthSettings> settings,
    TimeProvider time,
    ILogger<TokenPruningJob> logger) : IJob
{
    /// <summary>How long a row stays after the longest-lived token could have expired, for diagnosis.</summary>
    public static readonly TimeSpan Retention = TimeSpan.FromDays(14);

    public static readonly JobKey Key = new("token-pruning", "spundee");

    public async ValueTask Execute(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var threshold = time.GetUtcNow() - settings.Value.RefreshTokenLifetime - Retention;
        try
        {
            // Tokens first: an authorization goes only when it has none left.
            var removedTokens = await tokens.PruneAsync(threshold, cancellationToken);
            var removedAuthorizations = await authorizations.PruneAsync(threshold, cancellationToken);
            LogPruned(removedTokens, removedAuthorizations, threshold);
        }
        // OpenIddict collects the errors of its delete batches in an AggregateException.
        catch (Exception exception) when (exception is AggregateException or DbException or InvalidOperationException)
        {
            // Logged to the event log; the next run tries again.
            LogFailed(exception);
        }
    }

    [LoggerMessage(
        Level = LogLevel.Information,
        Message = "Pruned {Tokens} OAuth tokens and {Authorizations} authorizations created before {Threshold:u}")]
    private partial void LogPruned(long tokens, long authorizations, DateTimeOffset threshold);

    [LoggerMessage(Level = LogLevel.Error, Message = "Pruning OAuth tokens failed")]
    private partial void LogFailed(Exception exception);
}

internal static class TokenPruningSetup
{
    private static readonly TimeSpan CatchUpDelay = TimeSpan.FromMinutes(2);

    public static IServiceCollection AddSpundeeTokenPruning(this IServiceCollection services)
    {
        // Adds to the scheduler configured in JobsSetup (persistent store).
        services.AddQuartz(quartz =>
        {
            quartz.AddJob<TokenPruningJob>(job => job.WithIdentity(TokenPruningJob.Key).StoreDurably());
            quartz.AddTrigger(trigger => trigger
                .ForJob(TokenPruningJob.Key)
                .WithIdentity("token-pruning-daily", "spundee")
                // After sleep or hibernation the missed day runs once at wake-up.
                .WithSchedule(CronScheduleBuilder.Create("0 45 3 * * ?")
                    .WithMisfireInstruction(CronTriggerMisfireInstruction.FireAndProceed)));
            quartz.AddTrigger(trigger => trigger
                .ForJob(TokenPruningJob.Key)
                .WithIdentity("token-pruning-catch-up", "spundee")
                .StartAt(DateTimeOffset.UtcNow + CatchUpDelay)
                .WithSchedule(SimpleScheduleBuilder.Create()
                    .WithMisfireInstruction(SimpleTriggerMisfireInstruction.FireNow)));
        });
        return services;
    }
}
