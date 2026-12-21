using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;

namespace Spundee.Server.Tests;

/// <summary>
/// Runs the server in memory against a temporary data folder (SQLite file and blobs). The folder
/// is deleted when the factory is disposed, unless <paramref name="keepData"/> is set.
/// The Data Protection key ring is protected with <paramref name="certificateFile"/>
/// (<see cref="TestCertificates.Shared"/> unless given; empty for none), and the secrets pipe
/// gets its own name so tests never meet an installed service.
/// </summary>
public sealed class SpundeeServerFactory(
    string environment = "Development",
    string? dataDirectory = null,
    bool keepData = false,
    string? certificateFile = null,
    IReadOnlyList<string>? previousCertificateFiles = null,
    string? pipeName = null,
    IReadOnlyDictionary<string, string>? settings = null) : WebApplicationFactory<Program>
{
    public string DataDirectory { get; } = dataDirectory ?? NewDataDirectory();

    public string PipeName { get; } = pipeName ?? NewPipeName();

    /// <summary>A short unique pipe name (a Unix socket path has a length limit).</summary>
    public static string NewPipeName() => "spundee-test-" + Guid.NewGuid().ToString("N")[..12];

    public static string NewDataDirectory() =>
        Path.Combine(Path.GetTempPath(), "spundee-server-tests", Guid.NewGuid().ToString("N"));

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(environment);
        builder.UseSetting("Spundee:DataPath", DataDirectory);
        builder.UseSetting("Logging:LogLevel:Default", "Warning");
        builder.UseSetting("Spundee:Secrets:PipeName", PipeName);
        builder.UseSetting("Spundee:DataProtection:CertificateFile", certificateFile ?? TestCertificates.Shared);
        for (var i = 0; i < (previousCertificateFiles?.Count ?? 0); i++)
        {
            builder.UseSetting($"Spundee:DataProtection:PreviousCertificateFiles:{i}", previousCertificateFiles![i]);
        }

        foreach (var (key, value) in settings ?? new Dictionary<string, string>())
        {
            builder.UseSetting(key, value);
        }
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
