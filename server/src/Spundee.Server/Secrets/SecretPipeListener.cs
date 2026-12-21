using System.IO.Pipes;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;

namespace Spundee.Server.Secrets;

/// <summary>Settings of the local secrets pipe (<c>Spundee:Secrets</c>).</summary>
public sealed class SecretPipeSettings
{
    public const string SectionName = "Spundee:Secrets";

    /// <summary>Pipe name; <c>spundee-server-secrets</c> unless changed (tests use their own).</summary>
    public string PipeName { get; set; } = SecretPipeProtocol.DefaultPipeName;

    /// <summary>
    /// Windows: SID of the owner's Windows user, the only user besides the service's own that may
    /// connect. The install script sets it. Without it only the service's own user can connect.
    /// </summary>
    public string? OwnerSid { get; set; }
}

/// <summary>
/// Accepts <c>secrets set</c> requests from <c>Spundee.Server.exe secrets set &lt;name&gt;</c> over a
/// local named pipe, one connection at a time, and stores each value with <see cref="ISecretStore"/>
/// under the service's own identity.
/// </summary>
/// <remarks>
/// <para>Windows: the first instance is created with <c>FILE_FLAG_FIRST_PIPE_INSTANCE</c>, so a
/// pipe of the same name created earlier by someone else is never used; the next instance is
/// created before the current one closes, so the name is never free while the server runs. Every
/// instance has <c>PIPE_REJECT_REMOTE_CLIENTS</c> and an ACL that denies NETWORK and admits only
/// the service's user and the owner. The caller's token is checked again after it connects.</para>
/// <para>Elsewhere (the container): a Unix domain socket with <c>PipeOptions.CurrentUserOnly</c>,
/// which checks that the peer runs as the same user as the server (<c>docker exec</c> as the
/// image's user).</para>
/// </remarks>
internal sealed partial class SecretPipeListener(
    IServiceScopeFactory scopeFactory,
    SecretPipeSettings settings,
    ILogger<SecretPipeListener> logger) : BackgroundService
{
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(10);

    private readonly TaskCompletionSource _listening = new(TaskCreationOptions.RunContinuationsAsynchronously);

    /// <summary>Completes once the first pipe instance exists (or fails when it cannot be created).</summary>
    public Task Listening => _listening.Task;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Let the host finish starting before the loop runs.
        await Task.Yield();

        NamedPipeServerStream current;
        try
        {
            current = CreateServer(firstInstance: true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException)
        {
            // Never crash the server for this (a taken pipe name, or an invalid
            // Spundee:Secrets:OwnerSid); the secrets command stays unavailable.
            LogPipeUnavailable(exception, settings.PipeName);
            _listening.TrySetException(exception);
            return;
        }

        _listening.TrySetResult();
        LogListening(settings.PipeName);
        try
        {
            while (!stoppingToken.IsCancellationRequested)
            {
                try
                {
                    await current.WaitForConnectionAsync(stoppingToken);
                }
                catch (UnauthorizedAccessException)
                {
                    // Unix: CurrentUserOnly refused a peer running as another user.
                    LogCallerRejected("another user");
                    var replacement = CreateServer(firstInstance: false);
                    await current.DisposeAsync();
                    current = replacement;
                    continue;
                }

                // The next instance exists before this one closes: the name is never free.
                var next = CreateServer(firstInstance: false);
                await using (current)
                {
                    await HandleAsync(current, stoppingToken);
                }

                current = next;
            }
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
        {
            // Shutting down.
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException)
        {
            LogPipeUnavailable(exception, settings.PipeName);
        }
        finally
        {
            await current.DisposeAsync();
        }
    }

    private NamedPipeServerStream CreateServer(bool firstInstance)
    {
        if (OperatingSystem.IsWindows())
        {
            return WindowsPipes.CreateServer(
                settings.PipeName, WindowsPipes.CreateSecurity(SelfSid(), OwnerSid()), firstInstance);
        }

        return new NamedPipeServerStream(
            settings.PipeName,
            PipeDirection.InOut,
            NamedPipeServerStream.MaxAllowedServerInstances,
            PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
    }

    [SupportedOSPlatform("windows")]
    private static SecurityIdentifier SelfSid()
    {
        using var identity = WindowsIdentity.GetCurrent();
        return identity.User!;
    }

    [SupportedOSPlatform("windows")]
    private SecurityIdentifier? OwnerSid()
    {
        if (string.IsNullOrWhiteSpace(settings.OwnerSid))
        {
            return null;
        }

        try
        {
            return new SecurityIdentifier(settings.OwnerSid.Trim());
        }
        catch (ArgumentException exception)
        {
            throw new ArgumentException(
                $"{SecretPipeSettings.SectionName}:OwnerSid is not a valid SID (for example S-1-5-21-...).", exception);
        }
    }

    private async Task HandleAsync(NamedPipeServerStream pipe, CancellationToken stoppingToken)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
        timeout.CancelAfter(RequestTimeout);
        var cancellationToken = timeout.Token;
        try
        {
            if (!IsCallerAllowed(pipe, out var caller))
            {
                LogCallerRejected(caller);
                await SecretPipeProtocol.WriteResponseAsync(
                    pipe, SecretPipeStatus.NotAllowed, "This user may not set secrets.", cancellationToken);
                return;
            }

            string name;
            byte[] value;
            try
            {
                (name, value) = await SecretPipeProtocol.ReadSetRequestAsync(pipe, cancellationToken);
            }
            catch (InvalidDataException exception)
            {
                await SecretPipeProtocol.WriteResponseAsync(
                    pipe, SecretPipeStatus.InvalidRequest, exception.Message, cancellationToken);
                return;
            }

            try
            {
                await using var scope = scopeFactory.CreateAsyncScope();
                var store = scope.ServiceProvider.GetRequiredService<ISecretStore>();
                await store.SetAsync(name, value, cancellationToken);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(value);
            }

            LogSecretSet(name, caller);
            await SecretPipeProtocol.WriteResponseAsync(pipe, SecretPipeStatus.Ok, "Stored.", cancellationToken);
        }
        catch (OperationCanceledException) when (!stoppingToken.IsCancellationRequested)
        {
            LogRequestTimedOut();
        }
        catch (Exception exception) when (exception is IOException or EndOfStreamException)
        {
            // The client went away; nothing was stored unless SetAsync finished.
            LogClientDisconnected(exception.GetType().Name);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            // Only the type: a message could in theory echo input.
            LogStoreFailed(exception.GetType().Name);
            await TryWriteAsync(pipe, SecretPipeStatus.Failed, "The server could not store the secret; see its log.");
        }
    }

    private bool IsCallerAllowed(NamedPipeServerStream pipe, out string caller)
    {
        if (!OperatingSystem.IsWindows())
        {
            // PipeOptions.CurrentUserOnly already refused any peer running as another user.
            caller = "same user";
            return true;
        }

        var user = WindowsPipes.GetClientUser(pipe, out var fromNetwork);
        caller = user?.Value ?? "unknown";
        if (user is null || fromNetwork)
        {
            return false;
        }

        return user == SelfSid() || user == OwnerSid();
    }

    private static async Task TryWriteAsync(Stream pipe, SecretPipeStatus status, string message)
    {
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(2));
            await SecretPipeProtocol.WriteResponseAsync(pipe, status, message, timeout.Token);
        }
        catch (Exception exception) when (exception is IOException or OperationCanceledException)
        {
            // The client is gone.
        }
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Secrets pipe listening on {PipeName}")]
    private partial void LogListening(string pipeName);

    [LoggerMessage(Level = LogLevel.Error, Message = "Secrets pipe {PipeName} unavailable; the secrets command will not work")]
    private partial void LogPipeUnavailable(Exception exception, string pipeName);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Secrets pipe rejected caller {Caller}")]
    private partial void LogCallerRejected(string caller);

    [LoggerMessage(Level = LogLevel.Information, Message = "Secret {Name} set by {Caller}")]
    private partial void LogSecretSet(string name, string caller);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Secrets pipe request timed out")]
    private partial void LogRequestTimedOut();

    [LoggerMessage(Level = LogLevel.Warning, Message = "Secrets pipe client disconnected ({ErrorType})")]
    private partial void LogClientDisconnected(string errorType);

    [LoggerMessage(Level = LogLevel.Error, Message = "Storing a secret failed ({ErrorType})")]
    private partial void LogStoreFailed(string errorType);
}
