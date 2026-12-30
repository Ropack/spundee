using System.Net;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Web;

namespace Spundee.Server.Tests;

/// <summary>Serving the web frontend's build (TREK-106), here a made-up one.</summary>
public sealed class FrontendHostingTests : IDisposable
{
    private const string Shell = "<!doctype html><title>Shell</title>";
    private readonly string webRoot = Path.Combine(SpundeeServerFactory.NewDataDirectory(), "wwwroot");
    private readonly string manifest;

    public FrontendHostingTests()
    {
        Directory.CreateDirectory(Path.Combine(webRoot, "assets"));
        File.WriteAllText(Path.Combine(webRoot, "index.html"), Shell);
        File.WriteAllText(Path.Combine(webRoot, "assets", "app-1a2b3c.js"), "export {};");
        manifest = Path.Combine(webRoot, "..", "endpoints.json");
        File.WriteAllText(manifest, """
            {"Version":1,"ManifestType":"Publish","Endpoints":[{
              "Route":"assets/app-1a2b3c.js","AssetFile":"assets/app-1a2b3c.js","Selectors":[],"EndpointProperties":[],
              "ResponseHeaders":[{"Name":"Cache-Control","Value":"no-cache"},{"Name":"Content-Length","Value":"10"},
                {"Name":"Content-Type","Value":"text/javascript"},{"Name":"ETag","Value":"\"x\""},
                {"Name":"Last-Modified","Value":"Tue, 01 Jan 2030 00:00:00 GMT"}]}]}
            """);
    }

    [Theory]
    [InlineData("/")]
    [InlineData("/trades?year=2030")]
    [InlineData("/apiary")]
    // Swagger UI, which has no content security policy, is there in Development only.
    [InlineData("/swagger")]
    [InlineData("/swagger/x")]
    public async Task Pages_get_the_shell_without_a_sign_in(string path)
    {
        await using var factory = Factory();
        using var browser = factory.CreateBrowser();

        using var response = await browser.GetAsync(path, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal(Shell, await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
        Assert.Equal("no-cache", response.Headers.CacheControl?.ToString());
        var csp = response.Headers.GetValues("Content-Security-Policy").Single();
        Assert.Contains("default-src 'self'", csp, StringComparison.Ordinal);
        Assert.Contains("script-src 'self';", csp, StringComparison.Ordinal);
        Assert.Contains("frame-ancestors 'none'", csp, StringComparison.Ordinal);
        Assert.True(response.Headers.Contains("Permissions-Policy"));
    }

    [Fact]
    public async Task Hashed_assets_are_cached_for_long()
    {
        await using var factory = Factory();
        using var browser = factory.CreateBrowser();

        using var asset = await browser.GetAsync("/assets/app-1a2b3c.js", TestContext.Current.CancellationToken);
        using var missing = await browser.GetAsync("/assets/app-old.js", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, asset.StatusCode);
        Assert.Contains("immutable", asset.Headers.CacheControl?.ToString(), StringComparison.Ordinal);
        Assert.False(missing.IsSuccessStatusCode);
        Assert.DoesNotContain("immutable", missing.Headers.CacheControl?.ToString() ?? string.Empty, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("/api")]
    [InlineData("/api/unknown")]
    [InlineData("/API/unknown")]
    [InlineData("/bff/unknown")]
    [InlineData("/connect/unknown")]
    [InlineData("/mcp")]
    [InlineData("/.well-known/unknown")]
    [InlineData("/appsettings.json")]
    public async Task Unknown_server_paths_do_not_get_the_shell(string path)
    {
        await using var factory = Factory();
        using var browser = factory.CreateBrowser();

        using var response = await browser.GetAsync(path, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    public void Dispose() => Directory.Delete(Path.GetDirectoryName(webRoot)!, recursive: true);

    private SpundeeServerFactory Factory() => new(
        "Production",
        settings: new Dictionary<string, string> { ["webroot"] = webRoot },
        services: services => services.AddSingleton(new FrontendFiles(manifest)));
}
