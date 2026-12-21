using System.Net;

namespace Spundee.Server.Tests;

public sealed class HealthTests
{
    [Fact]
    public async Task Health_returns_ok_with_no_body()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();

        using var response = await client.GetAsync("/health", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        var body = await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
        Assert.Empty(body);
    }

    [Fact]
    public async Task Unknown_path_returns_not_found()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();

        using var response = await client.GetAsync("/", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }
}
