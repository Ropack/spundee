using Microsoft.Extensions.DependencyInjection;
using Quartz;
using Spundee.Server.Jobs;

namespace Spundee.Server.Tests;

public sealed class JobsTests
{
    [Fact]
    public async Task Scheduler_runs_on_the_persistent_store()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();
        var ct = TestContext.Current.CancellationToken;

        var scheduler = await factory.Services.GetRequiredService<ISchedulerFactory>().GetScheduler(ct);

        // The hosted service starts the scheduler once the application has started.
        var metadata = await scheduler.GetMetadata(ct);
        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (metadata.Status != SchedulerStatus.Running && DateTime.UtcNow < deadline)
        {
            await Task.Delay(50, ct);
            metadata = await scheduler.GetMetadata(ct);
        }

        Assert.Equal(SchedulerStatus.Running, metadata.Status);
        Assert.True(metadata.JobStorePersistent);
        Assert.Equal(JobsSetup.SchedulerInstanceName, metadata.SchedulerName);
    }
}
