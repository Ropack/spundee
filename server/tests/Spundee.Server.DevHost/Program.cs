using System.Net;
using System.Text.Encodings.Web;
using Microsoft.AspNetCore.Authentication.Google;
using Microsoft.AspNetCore.WebUtilities;
using Microsoft.Data.Sqlite;
using Spundee.Server;
using Spundee.Server.DevHost;

// The real server with a fake Google sign-in, to look at the web frontend in a browser without
// an account and without anyone's data (frontend/README.md). It listens on localhost only, uses a
// new temporary data folder with made-up trades and never contacts Google. It is a test tool: never deploy it.
// Not port 5080: the tunnel publishes that one, and nobody outside may reach a fake sign-in.
const string Address = "http://localhost:5081";
const string OwnerSubject = "1";
const string PartnerSubject = "2";

// The Vite server's origin when it is in front: SPUNDEE_ORIGIN=http://localhost:5173.
var origin = Environment.GetEnvironmentVariable("SPUNDEE_ORIGIN") ?? Address;
var data = Directory.CreateTempSubdirectory("spundee-devhost-").FullName;
var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    EnvironmentName = Environments.Development,
    ApplicationName = typeof(ServerSetup).Assembly.GetName().Name,
    // server/src/Spundee.Server, seen from bin/<configuration>/net10.0 of this project.
    ContentRootPath = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "../../../../../src/Spundee.Server")),
});
builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?>
{
    ["Kestrel:Endpoints:Http:Url"] = Address,
    // A tunnel to this port would pass the public name on: refuse it.
    ["AllowedHosts"] = "localhost;127.0.0.1",
    ["Spundee:DataPath"] = data,
    ["Spundee:Secrets:PipeName"] = Path.GetFileName(data),
    ["Spundee:Auth:Issuer"] = origin,
    ["Spundee:Auth:GoogleClientId"] = "fake",
    ["Spundee:Auth:AllowedGoogleSubjects:0"] = OwnerSubject,
    ["Spundee:Auth:AllowedGoogleSubjects:1"] = PartnerSubject,
    ["Spundee:Auth:OwnerGoogleSubject"] = OwnerSubject,
    ["Spundee:Exposure:RateLimit:SignInPermitsPerIp"] = "1000",
});
builder.AddSpundeeServer();
builder.Services.PostConfigure<GoogleOptions>(GoogleDefaults.AuthenticationScheme, options =>
{
    options.ClientSecret = "fake";
    // Another host name, so the redirects back are cross-site for the browser, as from Google.
    options.AuthorizationEndpoint = "http://127.0.0.1:5081/fake-google";
    options.Backchannel = new HttpClient(new FakeGoogleBackchannel());
});

var app = builder.Build();
app.MapGet("/fake-google", (HttpRequest request) =>
{
    var links = new[] { (OwnerSubject, "Test Owner"), (PartnerSubject, "Test Partner"), ("3", "Stranger, not allowed") }
        .Select(account => (account.Item2, Url: QueryHelpers.AddQueryString(origin + "/signin-google", new Dictionary<string, string?>
        {
            ["code"] = account.Item1,
            ["state"] = request.Query["state"],
        })))
        .Select(link => $"<p><a href=\"{HtmlEncoder.Default.Encode(link.Url)}\">{link.Item1}</a></p>");
    return Results.Content($"<!doctype html><title>Fake sign-in</title><h1>Fake sign-in</h1>{string.Concat(links)}", "text/html");
}).AllowAnonymous().ExcludeFromDescription();
app.UseSpundeeServer();
try
{
    await app.StartAsync();
    // After the start: it migrates the new database.
    await MadeUpTrades.AddAsync(app.Services);
    await app.WaitForShutdownAsync();
}
finally
{
    await app.DisposeAsync();
    // Pooled connections keep the database file open on Windows.
    SqliteConnection.ClearAllPools();
    Directory.Delete(data, recursive: true);
}

/// <summary>Answers for Google: the code is the subject of the chosen account, and so is the access token.</summary>
internal sealed class FakeGoogleBackchannel : HttpMessageHandler
{
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        if (request.Method == HttpMethod.Post)
        {
            var form = QueryHelpers.ParseQuery(await request.Content!.ReadAsStringAsync(cancellationToken));
            return Json(new { access_token = form["code"].ToString(), token_type = "Bearer", expires_in = 3600 });
        }

        var subject = request.Headers.Authorization?.Parameter;
        return Json(new
        {
            sub = subject,
            email = $"account{subject}@example.com",
            email_verified = true,
            name = subject == "1" ? "Test Owner" : "Test Partner",
        });
    }

    private static HttpResponseMessage Json(object value) => new(HttpStatusCode.OK) { Content = JsonContent.Create(value) };
}
