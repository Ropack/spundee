using System.Net;
using System.Text;
using System.Text.Json;

namespace Spundee.Server.Tests;

/// <summary>
/// A test double for Google's token and user info endpoints, plugged in as the Google handler's
/// backchannel. No request ever leaves the process and no real Google account is involved.
/// The next sign-in returns <see cref="Subject"/> and <see cref="EmailVerified"/>.
/// </summary>
public sealed class FakeGoogle : HttpMessageHandler
{
    public string Subject { get; set; } = "100000000000000000001";

    public bool EmailVerified { get; set; } = true;

    public string Email { get; set; } = "owner@example.com";

    public string Name { get; set; } = "Test Owner";

    /// <summary>Requests the Google handler made, as "METHOD url".</summary>
    public List<string> Requests { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Requests.Add($"{request.Method} {request.RequestUri}");
        if (request.Method == HttpMethod.Post && request.RequestUri!.Host == "oauth2.googleapis.com")
        {
            var form = await request.Content!.ReadAsStringAsync(cancellationToken);
            if (!form.Contains("code=google-code", StringComparison.Ordinal))
            {
                return new HttpResponseMessage(HttpStatusCode.BadRequest);
            }

            return Json(new { access_token = "google-access-token", token_type = "Bearer", expires_in = 3600 });
        }

        if (request.Method == HttpMethod.Get && request.RequestUri!.AbsoluteUri == "https://openidconnect.googleapis.com/v1/userinfo")
        {
            if (request.Headers.Authorization?.Parameter != "google-access-token")
            {
                return new HttpResponseMessage(HttpStatusCode.Unauthorized);
            }

            return Json(new { sub = Subject, email = Email, email_verified = EmailVerified, name = Name });
        }

        return new HttpResponseMessage(HttpStatusCode.NotFound);
    }

    private static HttpResponseMessage Json(object value) => new(HttpStatusCode.OK)
    {
        Content = new StringContent(JsonSerializer.Serialize(value), Encoding.UTF8, "application/json"),
    };
}
