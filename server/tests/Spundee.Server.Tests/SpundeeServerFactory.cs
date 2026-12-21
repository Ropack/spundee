using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;

namespace Spundee.Server.Tests;

/// <summary>
/// Runs the server in memory against a temporary data folder (SQLite file and blobs). The folder
/// is deleted when the factory is disposed, unless <paramref name="keepData"/> is set.
/// </summary>
public sealed class SpundeeServerFactory(
    string environment = "Development",
    string? dataDirectory = null,
    bool keepData = false) : WebApplicationFactory<Program>
{
    public string DataDirectory { get; } = dataDirectory ?? NewDataDirectory();

    public static string NewDataDirectory() =>
        Path.Combine(Path.GetTempPath(), "spundee-server-tests", Guid.NewGuid().ToString("N"));

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(environment);
        builder.UseSetting("Spundee:DataPath", DataDirectory);
        builder.UseSetting("Logging:LogLevel:Default", "Warning");
    }

    public override async ValueTask DisposeAsync()
    {
        await base.DisposeAsync();
        // Pooled connections keep the database file open on Windows.
        SqliteConnection.ClearAllPools();
        if (!keepData && Directory.Exists(DataDirectory))
        {
            Directory.Delete(DataDirectory, recursive: true);
        }
    }
}
