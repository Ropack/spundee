using System.Globalization;
using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.OpenIdConnect;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Spundee.Server.Auth;
using static OpenIddict.Abstractions.OpenIddictConstants;

namespace Spundee.Server.Web;

/// <summary>Whether a session may go on after its tokens were checked.</summary>
internal enum SessionState
{
    Valid,

    /// <summary>The tokens could not be refreshed now (a rate limit, an error); a later request may succeed.</summary>
    Unavailable,

    /// <summary>The server refused the refresh: the account was removed from the allow-list or the sign-in was revoked.</summary>
    Ended,
}

/// <summary>Refreshes and revokes the tokens of a web session at this server's own OAuth endpoints.</summary>
internal sealed partial class WebTokenClient(
    WebSessionStore sessions,
    OAuthServerInfo server,
    IOptionsMonitor<OpenIdConnectOptions> options,
    ILogger<WebTokenClient> logger)
{
    /// <summary>The access token is refreshed this long before it expires.</summary>
    private static readonly TimeSpan RefreshBefore = TimeSpan.FromMinutes(1);

    private const string ExpiresAt = "expires_at";

    /// <summary>
    /// Refreshes the session's tokens when the access token is about to expire. The refresh is
    /// what applies the allow-list and revocations to a running session, so a session whose
    /// access token expired and cannot be refreshed is not valid.
    /// </summary>
    public async Task<SessionState> EnsureFreshAsync(AuthenticationTicket ticket, DateTimeOffset now, CancellationToken cancellationToken)
    {
        if (!NeedsRefresh(ticket.Properties, now))
        {
            return SessionState.Valid;
        }

        if (WebSessionStore.KeyOf(ticket.Properties) is not { } key)
        {
            return SessionState.Ended;
        }

        using var gate = await sessions.LockAsync(key, cancellationToken);
        var current = gate is null ? null : await sessions.RetrieveAsync(key);
        if (current is null)
        {
            return SessionState.Ended;
        }

        // A parallel request may have refreshed the tokens while this one waited.
        if (!NeedsRefresh(current.Properties, now))
        {
            return SessionState.Valid;
        }

        // Not cancelled with the request: the server may already have redeemed the refresh token.
        var state = await RefreshAsync(current, now);
        if (state == SessionState.Valid)
        {
            await sessions.RenewAsync(key, current);
        }

        return state == SessionState.Unavailable && !IsExpired(current.Properties, now, TimeSpan.Zero)
            ? SessionState.Valid
            : state;
    }

    /// <summary>Revokes the refresh token. A failure is logged: the session ends anyway, and nobody else holds the token.</summary>
    public async Task RevokeAsync(AuthenticationProperties properties)
    {
        if (properties.GetTokenValue(OpenIdConnectParameterNames.RefreshToken) is not { } refreshToken)
        {
            return;
        }

        try
        {
            using var response = await PostAsync(AuthorizationEndpoints.RevocationPath, new()
            {
                [Parameters.Token] = refreshToken,
                [Parameters.TokenTypeHint] = TokenTypeHints.RefreshToken,
            });
            if (!response.IsSuccessStatusCode)
            {
                LogRevocationFailed(response.StatusCode, null);
            }
        }
        catch (Exception exception) when (exception is HttpRequestException or OperationCanceledException)
        {
            LogRevocationFailed(null, exception);
        }
    }

    private async Task<SessionState> RefreshAsync(AuthenticationTicket ticket, DateTimeOffset now)
    {
        if (ticket.Properties.GetTokenValue(OpenIdConnectParameterNames.RefreshToken) is not { } refreshToken)
        {
            return SessionState.Ended;
        }

        try
        {
            using var response = await PostAsync(AuthorizationEndpoints.TokenPath, new()
            {
                [Parameters.GrantType] = GrantTypes.RefreshToken,
                [Parameters.RefreshToken] = refreshToken,
            });
            if (response.StatusCode is HttpStatusCode.BadRequest or HttpStatusCode.Unauthorized)
            {
                LogSessionEnded();
                return SessionState.Ended;
            }

            if (!response.IsSuccessStatusCode)
            {
                LogRefreshFailed(response.StatusCode, null);
                return SessionState.Unavailable;
            }

            var tokens = await response.Content.ReadFromJsonAsync<JsonElement>();
            var expiresAt = now + TimeSpan.FromSeconds(tokens.GetProperty(Parameters.ExpiresIn).GetInt64());
            ticket.Properties.UpdateTokenValue(
                OpenIdConnectParameterNames.AccessToken, tokens.GetProperty(Parameters.AccessToken).GetString()!);
            ticket.Properties.UpdateTokenValue(
                OpenIdConnectParameterNames.RefreshToken, tokens.GetProperty(Parameters.RefreshToken).GetString()!);
            ticket.Properties.UpdateTokenValue(ExpiresAt, expiresAt.ToString("o", CultureInfo.InvariantCulture));
            return SessionState.Valid;
        }
        catch (Exception exception) when (exception is HttpRequestException or OperationCanceledException)
        {
            LogRefreshFailed(null, exception);
            return SessionState.Unavailable;
        }
    }

    private async Task<HttpResponseMessage> PostAsync(string path, Dictionary<string, string> form)
    {
        var client = options.Get(WebAuthSetup.OidcScheme);
        form[Parameters.ClientId] = client.ClientId!;
        form[Parameters.ClientSecret] = client.ClientSecret!;
        using var content = new FormUrlEncodedContent(form);
        return await client.Backchannel.PostAsync(new Uri(server.Issuer, path), content);
    }

    private static bool NeedsRefresh(AuthenticationProperties properties, DateTimeOffset now) =>
        IsExpired(properties, now, RefreshBefore);

    private static bool IsExpired(AuthenticationProperties properties, DateTimeOffset now, TimeSpan early) =>
        !DateTimeOffset.TryParse(
            properties.GetTokenValue(ExpiresAt),
            CultureInfo.InvariantCulture,
            DateTimeStyles.RoundtripKind,
            out var expiresAt)
        || now + early >= expiresAt;

    [LoggerMessage(Level = LogLevel.Information, Message = "A web session ended: its tokens can no longer be refreshed.")]
    private partial void LogSessionEnded();

    [LoggerMessage(Level = LogLevel.Warning, Message = "The tokens of a web session could not be refreshed (status {Status}).")]
    private partial void LogRefreshFailed(HttpStatusCode? status, Exception? exception);

    [LoggerMessage(Level = LogLevel.Warning, Message = "The refresh token of a web session could not be revoked at sign-out (status {Status}).")]
    private partial void LogRevocationFailed(HttpStatusCode? status, Exception? exception);
}
