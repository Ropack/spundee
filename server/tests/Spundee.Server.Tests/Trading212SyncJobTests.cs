using System.Collections.Concurrent;
using System.Net;
using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Quartz;
using Spundee.Server.Data;
using Spundee.Server.Investments;
using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

/// <summary>The sync job in the running server, with the key in the secret store and a fake Trading 212.</summary>
public sealed class Trading212SyncJobTests : IAsyncDisposable
{
    private readonly FakeTrading212 api = FakeTrading212.FromFixture();
    private readonly LogCollector log = new();
    private readonly SpundeeServerFactory factory;

    public Trading212SyncJobTests() => factory = CreateFactory();

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    public ValueTask DisposeAsync() => factory.DisposeAsync();

    [Fact]
    public async Task Imports_with_the_stored_key_and_never_logs_it()
    {
        await SetSecretAsync(Trading212SyncJob.ApiKeySecret, "fake-key");
        await SetSecretAsync(Trading212SyncJob.ApiSecretSecret, "fake-secret");

        await RunAsync();

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        Assert.Equal(7, await db.Set<Trade>().CountAsync(Ct));
        Assert.Equal(2, await db.Set<Dividend>().CountAsync(Ct));
        Assert.Equal(3, await db.Set<CashTransaction>().CountAsync(Ct));

        var basic = Convert.ToBase64String(Encoding.UTF8.GetBytes("fake-key:fake-secret"));
        Assert.All(api.Requests, r => Assert.Equal("Basic " + basic, r.Authorization));
        Assert.Contains(log.Messages, m => m.Contains("Trading 212 Trade synced", StringComparison.Ordinal));
        Assert.DoesNotContain(log.Messages, m =>
            m.Contains("fake-key", StringComparison.Ordinal)
            || m.Contains("fake-secret", StringComparison.Ordinal)
            || m.Contains(basic, StringComparison.Ordinal)
            || m.Contains("XS0000000001", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Does_nothing_without_a_key_and_names_a_missing_half()
    {
        await RunAsync();
        Assert.Contains(log.Messages, m => m.Contains("no API key is set", StringComparison.Ordinal));

        await SetSecretAsync(Trading212SyncJob.ApiKeySecret, "fake-key");
        await RunAsync();

        Assert.Contains(log.Messages, m => m.Contains("trading212.api-secret is not set", StringComparison.Ordinal));
        Assert.Empty(api.Requests);
    }

    [Fact]
    public async Task A_missing_scope_stops_only_its_kind_and_a_rejected_key_stops_the_run()
    {
        await SetSecretAsync(Trading212SyncJob.ApiKeySecret, "fake-key");
        await SetSecretAsync(Trading212SyncJob.ApiSecretSecret, "fake-secret");

        api.Intercept = r => r.RequestUri!.AbsolutePath == FakeTrading212.Orders ? FakeTrading212.Response(HttpStatusCode.Forbidden) : null;
        await RunAsync();
        Assert.Equal(3, api.Requests.Count);
        Assert.Contains(log.Messages, m => m.Contains("(scope_missing)", StringComparison.Ordinal));

        api.Requests.Clear();
        api.Intercept = _ => FakeTrading212.Response(HttpStatusCode.Unauthorized);
        await RunAsync();
        Assert.Single(api.Requests);
    }

    [Fact]
    public async Task Stops_with_the_server_and_leaves_the_mark_for_the_next_run()
    {
        await SetSecretAsync(Trading212SyncJob.ApiKeySecret, "fake-key");
        await SetSecretAsync(Trading212SyncJob.ApiSecretSecret, "fake-secret");
        using var stop = new CancellationTokenSource();
        api.Intercept = _ =>
        {
            stop.Cancel();
            throw new OperationCanceledException(stop.Token);
        };

        await RunAsync(stop.Token);

        await using var scope = factory.Services.CreateAsyncScope();
        var state = await scope.ServiceProvider.GetRequiredService<SpundeeDbContext>().Set<SyncState>().SingleAsync(Ct);
        Assert.NotNull(state.SyncStartedAtUtc);
        Assert.Null(state.LastSyncAtUtc);
    }

    [Fact]
    public async Task The_scheduler_runs_the_catch_up_after_start()
    {
        await using var server = CreateFactory(new Dictionary<string, string> { ["Spundee:Trading212:CatchUpDelay"] = "00:00:00" });
        using var client = server.CreateClient();

        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (!log.Messages.Any(m => m.Contains("no API key is set", StringComparison.Ordinal)) && DateTime.UtcNow < deadline)
        {
            await Task.Delay(50, Ct);
        }

        Assert.Contains(log.Messages, m => m.Contains("no API key is set", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Is_scheduled_with_a_catch_up_run_and_does_nothing_when_switched_off()
    {
        using var client = factory.CreateClient();
        var scheduler = await factory.Services.GetRequiredService<ISchedulerFactory>().GetScheduler(Ct);
        var triggers = await scheduler.GetTriggersOfJob(Trading212SyncJob.Key, Ct);
        Assert.Equal(
            ["trading212-sync-catch-up", "trading212-sync-schedule"],
            triggers.Select(t => t.Key.Name).Order(StringComparer.Ordinal));

        await using var off = CreateFactory(new Dictionary<string, string> { ["Spundee:Trading212:Enabled"] = "false" });
        await SetSecretAsync(Trading212SyncJob.ApiKeySecret, "fake-key", off);
        await SetSecretAsync(Trading212SyncJob.ApiSecretSecret, "fake-secret", off);
        await ActivatorUtilities.CreateInstance<Trading212SyncJob>(off.Services).Execute(null!, Ct);
        Assert.Empty(api.Requests);
    }

    private SpundeeServerFactory CreateFactory(Dictionary<string, string>? settings = null) => new(
        settings: new Dictionary<string, string>(settings ?? [])
        {
            // Everything, so that a leak at the lowest level would show too.
            ["Logging:LogLevel:Default"] = "Trace",
            ["Logging:LogLevel:Microsoft.AspNetCore"] = "Trace",
            ["Logging:LogLevel:Microsoft.EntityFrameworkCore"] = "Trace",
        },
        services: services =>
        {
            services.AddLogging(logging => logging.ClearProviders().AddProvider(log));
            services.AddHttpClient(Trading212Client.HttpClientName).ConfigurePrimaryHttpMessageHandler(() => api);
        });

    private async Task RunAsync(CancellationToken? cancellationToken = null) =>
        await ActivatorUtilities.CreateInstance<Trading212SyncJob>(factory.Services).Execute(null!, cancellationToken ?? Ct);

    private async Task SetSecretAsync(string name, string value, SpundeeServerFactory? server = null)
    {
        await using var scope = (server ?? factory).Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<ISecretStore>().SetAsync(name, Encoding.UTF8.GetBytes(value), Ct);
    }

    private sealed class LogCollector : ILoggerProvider, ILogger
    {
        public ConcurrentQueue<string> Messages { get; } = new();

        public ILogger CreateLogger(string categoryName) => this;

        public IDisposable? BeginScope<TState>(TState state)
            where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            Messages.Enqueue(formatter(state, exception) + exception);

        public void Dispose()
        {
        }
    }
}
