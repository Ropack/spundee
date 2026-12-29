using Microsoft.EntityFrameworkCore;
using Spundee.Server.Configuration;

namespace Spundee.Server.Data;

/// <summary>
/// Creates the data folder, switches the database to WAL mode and applies pending migrations
/// when the server starts, before the job scheduler starts.
/// </summary>
internal sealed partial class DatabaseInitializer(
    IServiceScopeFactory scopeFactory,
    ServerPaths paths,
    ILogger<DatabaseInitializer> logger) : IHostedService
{
    public async Task StartAsync(CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(paths.DataDirectory);

        await using var scope = scopeFactory.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();

        // WAL is stored in the database file, so setting it once is enough; repeating is a no-op.
        await db.Database.ExecuteSqlRawAsync("PRAGMA journal_mode=WAL;", cancellationToken);
        await db.Database.MigrateAsync(cancellationToken);

        LogReady(paths.DataDirectory);
    }

    public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    [LoggerMessage(Level = LogLevel.Information, Message = "Database ready in {DataDirectory}")]
    private partial void LogReady(string dataDirectory);
}
