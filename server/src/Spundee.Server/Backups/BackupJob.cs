using System.Security.Cryptography;
using Quartz;
using Spundee.Server.Configuration;

namespace Spundee.Server.Backups;

/// <summary>
/// The nightly backup (ADR-0024). Runs on the <see cref="BackupSettings.Schedule"/> cron trigger,
/// and once shortly after the server starts to catch up a night the PC was off; both skip when
/// the newest snapshot is recent.
/// </summary>
[DisallowConcurrentExecution]
internal sealed partial class BackupJob(
    BackupWriter writer,
    BackupSettings settings,
    ServerPaths paths,
    IHostEnvironment environment,
    ILogger<BackupJob> logger) : IJob
{
    public static readonly JobKey Key = new("backup", "spundee");

    public async ValueTask Execute(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(context);
        // The job store is persistent: the triggers of an earlier start still fire when it is off.
        if (!settings.Enabled)
        {
            return;
        }

        try
        {
            var target = settings.ResolveTarget(paths, environment.ContentRootPath);
            var keyFile = settings.ResolvePublicKeyFile(environment.ContentRootPath);
            using var publicKey = keyFile is null ? null : BackupEncryption.LoadPublicKey(keyFile);
            await writer.CreateAsync(target, publicKey, settings, force: false, cancellationToken);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
            or InvalidOperationException or CryptographicException or InvalidDataException
            or Microsoft.Data.Sqlite.SqliteException or System.Text.Json.JsonException)
        {
            // Logged to the event log; the next night tries again.
            LogFailed(exception);
        }
    }

    [LoggerMessage(Level = LogLevel.Error, Message = "Backup failed")]
    private partial void LogFailed(Exception exception);
}

internal static class BackupsSetup
{
    public static IServiceCollection AddSpundeeBackups(this IServiceCollection services, IConfiguration configuration)
    {
        var settings = BackupSettings.Bind(configuration);
        services.AddSingleton(settings);
        services.AddSingleton<BackupWriter>();
        if (!settings.Enabled)
        {
            return services;
        }

        // Adds to the scheduler configured in JobsSetup (persistent store).
        services.AddQuartz(quartz =>
        {
            quartz.AddJob<BackupJob>(job => job.WithIdentity(BackupJob.Key).StoreDurably());
            quartz.AddTrigger(trigger => trigger
                .ForJob(BackupJob.Key)
                .WithIdentity("backup-nightly", "spundee")
                // After sleep or hibernation the missed night runs once at wake-up.
                .WithSchedule(CronScheduleBuilder.Create(settings.Schedule)
                    .WithMisfireInstruction(CronTriggerMisfireInstruction.FireAndProceed)));
            quartz.AddTrigger(trigger => trigger
                .ForJob(BackupJob.Key)
                .WithIdentity("backup-catch-up", "spundee")
                .StartAt(DateTimeOffset.UtcNow + settings.CatchUpDelay)
                .WithSchedule(SimpleScheduleBuilder.Create()
                    .WithMisfireInstruction(SimpleTriggerMisfireInstruction.FireNow)));
        });
        return services;
    }
}
