namespace Spundee.Server.Investments;

/// <summary>
/// A failed Trading 212 import. Messages are written to the log, so they name endpoints, field
/// names and status codes only: never the key, a response body or an imported value.
/// </summary>
public sealed class Trading212Exception(string code, string message) : Exception(message)
{
    public const string InvalidNumber = "invalid_number";
    public const string InvalidTime = "invalid_time";
    public const string UnexpectedItem = "unexpected_item";
    public const string UnexpectedResponse = "unexpected_response";
    public const string Unauthorized = "unauthorized";
    public const string ScopeMissing = "scope_missing";
    public const string RateLimited = "rate_limited";
    public const string HttpError = "http_error";
    public const string NetworkError = "network_error";

    /// <summary>Stable machine-readable code, the same codes as the CLI.</summary>
    public string Code { get; } = code;
}
