using System.IO.Pipes;
using System.Runtime.Versioning;
using System.Security.Principal;

namespace Spundee.Server.Secrets;

/// <summary>
/// The command's end of the secrets pipe: connects, checks that the pipe server is the Spundee
/// server before anything is sent, sends one set request and reads the answer.
/// </summary>
internal sealed class SecretPipeClient(string pipeName, Func<NamedPipeClientStream, string?>? verifyServer = null)
{
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(5);

    /// <summary>
    /// Sends the value. Returns the server's status and message; throws
    /// <see cref="UnauthorizedAccessException"/> when the pipe server is not trusted (nothing was sent).
    /// </summary>
    public async Task<(SecretPipeStatus Status, string Message)> SetAsync(
        string name, ReadOnlyMemory<byte> utf8Value, CancellationToken cancellationToken)
    {
        await using var pipe = Connect();
        await pipe.ConnectAsync(ConnectTimeout, cancellationToken);

        var problem = (verifyServer ?? VerifyServer)(pipe);
        if (problem is not null)
        {
            throw new UnauthorizedAccessException(problem);
        }

        await SecretPipeProtocol.WriteSetRequestAsync(pipe, name, utf8Value, cancellationToken);
        return await SecretPipeProtocol.ReadResponseAsync(pipe, cancellationToken);
    }

    private NamedPipeClientStream Connect()
    {
        if (OperatingSystem.IsWindows())
        {
            // Only the rights the pipe ACL grants the owner; Identification lets the server read
            // the caller's identity but not act as the caller.
            return new NamedPipeClientStream(
                ".",
                pipeName,
                WindowsPipes.ClientRights,
                PipeOptions.Asynchronous,
                TokenImpersonationLevel.Identification,
                HandleInheritability.None);
        }

        // Unix: CurrentUserOnly checks that the socket's peer runs as this user.
        return new NamedPipeClientStream(
            ".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
    }

    /// <summary>
    /// Null when the pipe server is trusted, else the reason. On Windows the server is trusted
    /// when the pipe is owned by this user (the server runs in the owner's session, for example
    /// <c>dotnet run</c>), or when it is owned by <c>NT SERVICE\SpundeeServer</c> and the process
    /// serving it is the running SpundeeServer service. A user can only make a pipe owned by
    /// itself, so another local user cannot pass either check by creating the pipe first.
    /// </summary>
    public static string? VerifyServer(NamedPipeClientStream pipe)
    {
        if (!OperatingSystem.IsWindows())
        {
            // PipeOptions.CurrentUserOnly already checked the peer.
            return null;
        }

        using var self = WindowsIdentity.GetCurrent();
        return VerifyWindowsServer(pipe, ServerSetup.ServiceName, self.User!);
    }

    [SupportedOSPlatform("windows")]
    internal static string? VerifyWindowsServer(
        NamedPipeClientStream pipe, string serviceName, SecurityIdentifier currentUser)
    {
        var owner = WindowsPipes.GetPipeOwner(pipe);
        if (owner is not null && owner == currentUser)
        {
            return null;
        }

        var serviceSid = WindowsPipes.GetServiceAccountSid(serviceName);
        if (owner is null || serviceSid is null || owner != serviceSid)
        {
            return $"The secrets pipe is not owned by the {serviceName} service or by you; nothing was sent.";
        }

        var servicePid = WindowsPipes.GetServiceProcessId(serviceName);
        var serverPid = WindowsPipes.GetServerProcessId(pipe);
        return servicePid == serverPid
            ? null
            : $"The secrets pipe is not served by the running {serviceName} service; nothing was sent.";
    }
}
