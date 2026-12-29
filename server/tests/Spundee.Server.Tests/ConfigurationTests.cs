using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Hosting;
using Spundee.Server.Configuration;

namespace Spundee.Server.Tests;

public sealed class ConfigurationTests
{
    private static IConfiguration ShippedSettings() => new ConfigurationBuilder()
        .SetBasePath(AppContext.BaseDirectory)
        .AddJsonFile("appsettings.json", optional: false)
        .Build();

    [Fact]
    public void Kestrel_listens_on_loopback_only()
    {
        var endpoints = ShippedSettings().GetSection("Kestrel:Endpoints").GetChildren().ToList();

        Assert.NotEmpty(endpoints);
        foreach (var endpoint in endpoints)
        {
            var url = new Uri(endpoint["Url"]!);
            Assert.Equal(Uri.UriSchemeHttp, url.Scheme);
            Assert.Equal("localhost", url.Host);
        }
    }

    [Fact]
    public void Shipped_allowed_hosts_are_loopback_names_only()
    {
        // The public name is machine-specific; it is added as a service setting (TREK-108).
        var hosts = ShippedSettings()["AllowedHosts"]!.Split(';');

        Assert.Equal(["localhost", "127.0.0.1", "[::1]"], hosts);
    }

    [Fact]
    public void Request_body_size_is_limited()
    {
        var limit = ShippedSettings().GetValue<long?>("Kestrel:Limits:MaxRequestBodySize");

        Assert.NotNull(limit);
        Assert.InRange(limit.Value, 1, 30_000_000);
    }

    [Fact]
    public void Configured_relative_data_path_is_resolved_against_the_content_root()
    {
        var root = Path.Combine(Path.GetTempPath(), "content-root");
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?> { [ServerPaths.DataPathKey] = "App_Data" })
            .Build();

        var paths = ServerPaths.Resolve(configuration, new TestEnvironment(root));

        Assert.Equal(Path.Combine(root, "App_Data"), paths.DataDirectory);
        Assert.Equal(Path.Combine(root, "App_Data", "blobs"), paths.BlobDirectory);
    }

    [Fact]
    public void Default_data_path_follows_the_platform()
    {
        var paths = ServerPaths.Resolve(new ConfigurationBuilder().Build(), new TestEnvironment(Path.GetTempPath()));

        var expected = OperatingSystem.IsWindows()
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "spundee", "server")
            : "/var/lib/spundee";
        Assert.Equal(expected, paths.DataDirectory);
    }

    private sealed class TestEnvironment(string contentRoot) : IHostEnvironment
    {
        public string EnvironmentName { get; set; } = Environments.Production;
        public string ApplicationName { get; set; } = "Spundee.Server";
        public string ContentRootPath { get; set; } = contentRoot;
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
    }
}
