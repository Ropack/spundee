using System.Collections.Concurrent;
using System.Security.Cryptography;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.IdentityModel.Tokens;

namespace Spundee.Server.Web;

/// <summary>
/// The sessions of the web frontend, in memory (ADR-0028). The browser's cookie holds only the
/// random session key; the OAuth tokens stay here. A restart of the server ends every session,
/// and no token of a session reaches the database or its backups.
/// </summary>
/// <remarks>
/// Tickets are kept serialized, so every request works on its own copy. Only a sign-in creates a
/// session, so the number of sessions is bounded by the sign-in rate limit and the allow-list.
/// </remarks>
internal sealed class WebSessionStore(WebSettings settings, TimeProvider time) : ITicketStore
{
    /// <summary>Property of a ticket that holds its own session key.</summary>
    private const string KeyProperty = ".spundee.session";

    private readonly ConcurrentDictionary<string, Session> sessions = new(StringComparer.Ordinal);

    public static string? KeyOf(AuthenticationProperties properties) => properties.GetString(KeyProperty);

    public Task<string> StoreAsync(AuthenticationTicket ticket)
    {
        ArgumentNullException.ThrowIfNull(ticket);
        RemoveIdle();
        var key = Base64UrlEncoder.Encode(RandomNumberGenerator.GetBytes(32));
        ticket.Properties.SetString(KeyProperty, key);
        sessions[key] = new Session(TicketSerializer.Default.Serialize(ticket)) { LastUsed = time.GetUtcNow() };
        return Task.FromResult(key);
    }

    /// <summary>Replaces the ticket of a session. A session that ended meanwhile stays ended.</summary>
    public Task RenewAsync(string key, AuthenticationTicket ticket)
    {
        ArgumentNullException.ThrowIfNull(ticket);
        if (sessions.TryGetValue(key, out var session))
        {
            ticket.Properties.SetString(KeyProperty, key);
            session.Ticket = TicketSerializer.Default.Serialize(ticket);
        }

        return Task.CompletedTask;
    }

    public Task<AuthenticationTicket?> RetrieveAsync(string key)
    {
        if (!sessions.TryGetValue(key, out var session))
        {
            return Task.FromResult<AuthenticationTicket?>(null);
        }

        if (IsIdle(session))
        {
            sessions.TryRemove(key, out _);
            return Task.FromResult<AuthenticationTicket?>(null);
        }

        return Task.FromResult(TicketSerializer.Default.Deserialize(session.Ticket));
    }

    /// <summary>Restarts the idle time. Reading a session does not: the request may still be refused.</summary>
    public void Touch(string key)
    {
        if (sessions.TryGetValue(key, out var session))
        {
            session.LastUsed = time.GetUtcNow();
        }
    }

    public Task RemoveAsync(string key)
    {
        sessions.TryRemove(key, out _);
        return Task.CompletedTask;
    }

    /// <summary>Waits for the session's lock, so parallel requests refresh its tokens once. Null when the session ended.</summary>
    public async Task<IDisposable?> LockAsync(string key, CancellationToken cancellationToken)
    {
        if (!sessions.TryGetValue(key, out var session))
        {
            return null;
        }

        await session.Gate.WaitAsync(cancellationToken);
        return new Releaser(session.Gate);
    }

    private bool IsIdle(Session session) => time.GetUtcNow() - session.LastUsed >= settings.IdleTimeout;

    private void RemoveIdle()
    {
        foreach (var (key, session) in sessions)
        {
            if (IsIdle(session))
            {
                sessions.TryRemove(key, out _);
            }
        }
    }

    // The semaphore's wait handle is never used, so there is nothing to dispose.
    private sealed class Session(byte[] ticket)
    {
        public byte[] Ticket { get; set; } = ticket;

        public DateTimeOffset LastUsed { get; set; }

        public SemaphoreSlim Gate { get; } = new(1, 1);
    }

    private sealed class Releaser(SemaphoreSlim gate) : IDisposable
    {
        public void Dispose() => gate.Release();
    }
}
