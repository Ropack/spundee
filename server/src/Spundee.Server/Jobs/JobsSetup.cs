using Quartz;
using Spundee.Server.Configuration;

namespace Spundee.Server.Jobs;

/// <summary>
/// Quartz.NET with a persistent job store in the server database (ADR-0021). The jobs
/// register themselves (backups, Trading 212); each is idempotent and catches up after the PC was off.
/// </summary>
/// <remarks>
/// The job store tables are created by an EF Core migration (<c>InitialCreate</c>), so all
/// schema changes go through migrations; Quartz only validates the schema at start.
/// </remarks>
internal static class JobsSetup
{
    public const string SchedulerInstanceName = "spundee";

    public static IServiceCollection AddSpundeeJobs(this IServiceCollection services, ServerPaths paths)
    {
        services.AddQuartz(quartz =>
        {
            quartz.ConfigureScheduler(scheduler => scheduler.InstanceName = SchedulerInstanceName);
            quartz.UsePersistentStore(store =>
            {
                store.UseSqlite(paths.ConnectionString);
                store.ConfigureStore(options =>
                {
                    // Job data as readable name/value strings, not serialized objects.
                    options.StoreJobDataAsStrings = true;
                    options.SchemaProvisioning = SchemaProvisioning.Validate;
                });
            });
        });
        services.AddQuartzHostedService(options => options.WaitForJobsToComplete = true);
        return services;
    }
}
