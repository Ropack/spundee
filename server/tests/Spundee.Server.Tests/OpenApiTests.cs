using System.Net;

namespace Spundee.Server.Tests;

public sealed class OpenApiTests
{
    [Theory]
    [InlineData("/openapi/v1.json")]
    [InlineData("/swagger/index.html")]
    public async Task Development_serves_openapi_and_swagger_ui(string path)
    {
        await using var factory = new SpundeeServerFactory("Development");
        using var client = factory.CreateClient();

        using var response = await client.GetAsync(path, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }

    [Theory]
    [InlineData("/openapi/v1.json")]
    [InlineData("/swagger/index.html")]
    public async Task Production_serves_neither(string path)
    {
        await using var factory = new SpundeeServerFactory("Production");
        using var client = factory.CreateClient();

        using var response = await client.GetAsync(path, TestContext.Current.CancellationToken);

        // Not mapped; the fallback authorization policy answers any unmapped path with 401.
        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }
}
