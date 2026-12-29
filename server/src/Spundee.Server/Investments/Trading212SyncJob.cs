using Quartz;
using Spundee.Server.Data;
using Spundee.Server.Secrets;

namespace Spundee.Server.Investments;

/// <summary>Settings of the Trading 212 sync, bound from <c>Spundee:Trading212</c>.</summary>
public sealed class Trading212Settings
{
    public const string SectionName = "Spundee:Trading212";

    public bool Enabled { get; set; } = true;

    /// <summary>Quartz cron expression (server local time). Default: every six hours.</summary>
    public string Schedule { get; set; } = "0 20 0/6 * * ?";

    /// <summary>Delay after server start of the run that catches up the time the PC was off.</summary>
    public TimeSpan CatchUpDelay { get; set; } = TimeSpan.FromMinutes(2);
}

/// <summary>
/// Pulls the Trading 212 history into the server database (ADR-0027). Idempotent: every run
/// continues from what is stored, so a run missed while the PC was off needs no special care.
/// </summary>
[DisallowConcurrentExecution]
internal sealed partial class Trading212SyncJob(
    Trading212Settings settings,
    IServiceScopeFactory scopeFactory,
    IHttpClientFactory httpClientFactory,
    IHostApplicationLifetime lifetime,
    TimeProvider time,
    ILogger<Trading212SyncJob> logger) : IJob
{
    public static readonly JobKey Key = new("trading212-sync", "spundee");

    /// <summary>Names in the secret store; the owner sets both with <c>secrets set</c>.</summary>
    public const string ApiKeySecret = "trading212.api-key";
    public const string ApiSecretSecret = "trading212.api-secret";

    public async ValueTask Execute(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        // The persistent job store keeps the triggers of an earlier start, so switching the sync
        // off is checked here and not only at registration.
        if (!settings.Enabled)
        {
            return;
        }

        // A sync may wait minutes for a rate limit; it must not hold up a server stop.
        using var stopping = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, lifetime.ApplicationStopping);
        try
        {
            if (await ReadCredentialsAsync(stopping.Token) is { } credentials)
            {
                await SyncAsync(credentials, stopping.Token);
            }
        }
        catch (OperationCanceledException) when (stopping.IsCancellationRequested)
        {
            LogInterrupted();
        }
    }

    private async Task<Trading212Credentials?> ReadCredentialsAsync(CancellationToken cancellationToken)
    {
        await using var scope = scopeFactory.CreateAsyncScope();
        var secrets = scope.ServiceProvider.GetRequiredService<ISecretStore>();
        var key = (await secrets.GetAsync(ApiKeySecret, cancellationToken))?.Trim();
        var secret = (await secrets.GetAsync(ApiSecretSecret, cancellationToken))?.Trim();
        if (string.IsNullOrEmpty(key) && string.IsNullOrEmpty(secret))
        {
            LogNotConfigured();
            return null;
        }

        if (string.IsNullOrEmpty(key) || string.IsNullOrEmpty(secret))
        {
            LogSecretMissing(string.IsNullOrEmpty(key) ? ApiKeySecret : ApiSecretSecret);
            return null;
        }

        return new Trading212Credentials(key, secret);
    }

    private async Task SyncAsync(Trading212Credentials credentials, CancellationToken cancellationToken)
    {
        using var http = httpClientFactory.CreateClient(Trading212Client.HttpClientName);
        var client = new Trading212Client(http, credentials, time);
        foreach (var kind in Enum.GetValues<HistoryKind>())
        {
            await using var scope = scopeFactory.CreateAsyncScope();
            var importer = new Trading212Importer(scope.ServiceProvider.GetRequiredService<SpundeeDbContext>(), time);
            try
            {
                var counts = await importer.SyncAsync(client, kind, cancellationToken);
                LogSynced(kind, counts.Full, counts.Pages, counts.Items, counts.Added, counts.Matched, counts.Updated);
                if (counts.Unmapped > 0)
                {
                    LogUnmapped(kind, counts.Unmapped, string.Join(' ', counts.Problems));
                }
            }
            catch (Trading212Exception exception)
            {
                // The next run tries again; the mark left in the sync state makes it read every page.
                LogFailed(kind, exception.Code, exception.Message);
                if (exception.Code is Trading212Exception.Unauthorized
                    or Trading212Exception.NetworkError
                    or Trading212Exception.RateLimited)
                {
                    return; // The other kinds would fail the same way.
                }
            }
        }
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Trading 212 sync skipped: no API key is set")]
    private partial void LogNotConfigured();

    [LoggerMessage(Level = LogLevel.Warning, Message = "Trading 212 sync skipped: the secret {SecretName} is not set")]
    private partial void LogSecretMissing(string secretName);

    [LoggerMessage(Level = LogLevel.Information, Message = "Trading 212 {Kind} synced (all pages: {Full}): {Pages} pages, {Items} items, {Added} added, {Matched} matched, {Updated} updated")]
    private partial void LogSynced(HistoryKind kind, bool full, int pages, int items, int added, int matched, int updated);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Trading 212 {Kind}: {Count} items were kept raw but not understood. {Problems}")]
    private partial void LogUnmapped(HistoryKind kind, int count, string problems);

    [LoggerMessage(Level = LogLevel.Error, Message = "Trading 212 {Kind} sync failed ({Code}): {Reason}")]
    private partial void LogFailed(HistoryKind kind, string code, string reason);

    [LoggerMessage(Level = LogLevel.Information, Message = "Trading 212 sync interrupted by the server stopping; the next run reads every page")]
    private partial void LogInterrupted();
}

internal static class Trading212Setup
{
    public static IServiceCollection AddTrading212Sync(this IServiceCollection services, IConfiguration configuration)
    {
        var settings = new Trading212Settings();
        configuration.GetSection(Trading212Settings.SectionName).Bind(settings);
        services.AddSingleton(settings);

        services.AddHttpClient(Trading212Client.HttpClientName, http =>
            {
                http.Timeout = TimeSpan.FromSeconds(60);
                http.MaxResponseContentBufferSize = 16 * 1024 * 1024;
            })
            .ConfigurePrimaryHttpMessageHandler(() => new SocketsHttpHandler
            {
                // The key goes to the live host only, never along a redirect.
                AllowAutoRedirect = false,
                UseCookies = false,
            })
            // The default loggers write request headers at the Trace level.
            .RemoveAllLoggers();

        if (!settings.Enabled)
        {
            return services;
        }

        // Adds to the scheduler configured in JobsSetup (persistent store).
        services.AddQuartz(quartz =>
        {
            quartz.AddJob<Trading212SyncJob>(job => job.WithIdentity(Trading212SyncJob.Key).StoreDurably());
            quartz.AddTrigger(trigger => trigger
                .ForJob(Trading212SyncJob.Key)
                .WithIdentity("trading212-sync-schedule", "spundee")
                // After sleep or hibernation the missed runs become one at wake-up.
                .WithSchedule(CronScheduleBuilder.Create(settings.Schedule)
                    .WithMisfireInstruction(CronTriggerMisfireInstruction.FireAndProceed)));
            quartz.AddTrigger(trigger => trigger
                .ForJob(Trading212SyncJob.Key)
                .WithIdentity("trading212-sync-catch-up", "spundee")
                .StartAt(DateTimeOffset.UtcNow + settings.CatchUpDelay)
                .WithSchedule(SimpleScheduleBuilder.Create()
                    .WithMisfireInstruction(SimpleTriggerMisfireInstruction.FireNow)));
        });
        return services;
    }
}
