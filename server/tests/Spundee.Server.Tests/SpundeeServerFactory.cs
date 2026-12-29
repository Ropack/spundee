using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Web;

namespace Spundee.Server.Tests;

/// <summary>
/// Runs the server in memory against a temporary data folder (SQLite file and blobs). The folder
/// is deleted when the factory is disposed, unless <paramref name="keepData"/> is set.
/// The Data Protection key ring is protected with <paramref name="certificateFile"/>
/// (<see cref="TestCertificates.Shared"/> unless given; empty for none), and the secrets pipe
/// gets its own name so tests never meet an installed service. The OAuth issuer is
/// <see cref="Issuer"/> unless <paramref name="settings"/> sets another; <paramref name="services"/>
/// replaces services (test doubles) after the server's own registrations.
/// </summary>
public sealed class SpundeeServerFactory(
    string environment = "Development",
    string? dataDirectory = null,
    bool keepData = false,
    string? certificateFile = null,
    IReadOnlyList<string>? previousCertificateFiles = null,
    string? pipeName = null,
    IReadOnlyDictionary<string, string>? settings = null,
    Action<IServiceCollection>? services = null) : WebApplicationFactory<Program>
{
    public string DataDirectory { get; } = dataDirectory ?? NewDataDirectory();

    public string PipeName { get; } = pipeName ?? NewPipeName();

    /// <summary>Default OAuth issuer of the test server; clients use it as their base address.</summary>
    public const string Issuer = "https://localhost";

    /// <summary>A client against <see cref="Issuer"/> that keeps cookies and does not follow redirects.</summary>
    public HttpClient CreateBrowser() => CreateClient(new WebApplicationFactoryClientOptions
    {
        BaseAddress = new Uri(Issuer),
        AllowAutoRedirect = false,
        HandleCookies = true,
    });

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
        builder.UseSetting("Spundee:Auth:Issuer", Issuer);
        for (var i = 0; i < (previousCertificateFiles?.Count ?? 0); i++)
        {
            builder.UseSetting($"Spundee:DataProtection:PreviousCertificateFiles:{i}", previousCertificateFiles![i]);
        }

        foreach (var (key, value) in settings ?? new Dictionary<string, string>())
        {
            builder.UseSetting(key, value);
        }

        // Not the frontend build that may be in the project folder; FrontendHostingTests set their own.
        if (settings?.ContainsKey(WebHostDefaults.WebRootKey) != true)
        {
            builder.UseWebRoot(Path.Combine(DataDirectory, "no-frontend"));
            // In Development the build's asset manifest would bring that folder back.
            builder.UseSetting(WebHostDefaults.StaticWebAssetsKey, Path.Combine(DataDirectory, "no-manifest.json"));
        }

        builder.ConfigureTestServices(collection =>
        {
            // The in-memory server listens on no address; a real one (UseKestrel) does.
            collection.AddSingleton(sp => sp.GetRequiredService<IServer>() is TestServer server
                ? new OwnServerTransport(server.CreateHandler(), () => new Uri("http://localhost/"))
                : OwnServerTransport.Loopback(sp.GetRequiredService<IServer>()));
            services?.Invoke(collection);
        });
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
