using System.ComponentModel;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace Spundee.Server.Secrets;

/// <summary>
/// Windows parts of the secrets pipe: a hardened server pipe, the caller check in the service
/// and the server check in the command (ADR-0021, follow-up work item 4).
/// </summary>
[SupportedOSPlatform("windows")]
internal static partial class WindowsPipes
{
    /// <summary>NT AUTHORITY\NETWORK: present in the token of every client that logs on over the network.</summary>
    public static readonly SecurityIdentifier NetworkSid = new(WellKnownSidType.NetworkSid, null);

    /// <summary>
    /// Rights the owner's command gets on the pipe: read and write data, read attributes and the
    /// security descriptor (to check the pipe owner). Not <c>CreateNewInstance</c>, so the owner
    /// cannot create a second server instance either.
    /// </summary>
    public const PipeAccessRights ClientRights =
        PipeAccessRights.ReadData | PipeAccessRights.WriteData | PipeAccessRights.ReadAttributes
        | PipeAccessRights.ReadPermissions | PipeAccessRights.Synchronize;

    private const uint PipeAccessDuplex = 0x00000003;
    private const uint FileFlagFirstPipeInstance = 0x00080000;
    private const uint FileFlagOverlapped = 0x40000000;
    private const uint PipeTypeByte = 0x00000000;
    private const uint PipeReadModeByte = 0x00000000;
    private const uint PipeWait = 0x00000000;
    private const uint PipeRejectRemoteClients = 0x00000008;
    private const uint MaxInstances = 2;
    private const uint BufferSize = 4096;

    /// <summary>
    /// The pipe's security descriptor: owned by the service's own user; full control for that
    /// user, read and write for the owner's Windows user; everyone on the network denied.
    /// </summary>
    public static PipeSecurity CreateSecurity(SecurityIdentifier serviceUser, SecurityIdentifier? ownerUser)
    {
        var security = new PipeSecurity();
        security.SetOwner(serviceUser);
        security.AddAccessRule(new PipeAccessRule(NetworkSid, PipeAccessRights.FullControl, AccessControlType.Deny));
        security.AddAccessRule(new PipeAccessRule(serviceUser, PipeAccessRights.FullControl, AccessControlType.Allow));
        if (ownerUser is not null && ownerUser != serviceUser)
        {
            security.AddAccessRule(new PipeAccessRule(ownerUser, ClientRights, AccessControlType.Allow));
        }

        return security;
    }

    /// <summary>
    /// Creates one server instance of <c>\\.\pipe\{name}</c> with <c>PIPE_REJECT_REMOTE_CLIENTS</c>.
    /// With <paramref name="firstInstance"/> (<c>FILE_FLAG_FIRST_PIPE_INSTANCE</c>) it fails
    /// when the name already exists, so a pipe someone else created first is never used.
    /// </summary>
    public static unsafe NamedPipeServerStream CreateServer(string name, PipeSecurity security, bool firstInstance)
    {
        var descriptor = security.GetSecurityDescriptorBinaryForm();
        var openMode = PipeAccessDuplex | FileFlagOverlapped | (firstInstance ? FileFlagFirstPipeInstance : 0);
        var pipeMode = PipeTypeByte | PipeReadModeByte | PipeWait | PipeRejectRemoteClients;
        SafePipeHandle handle;
        fixed (byte* pDescriptor = descriptor)
        {
            var attributes = new SecurityAttributes
            {
                Length = (uint)sizeof(SecurityAttributes),
                SecurityDescriptor = pDescriptor,
                InheritHandle = 0,
            };
            handle = CreateNamedPipe(
                @"\\.\pipe\" + name, openMode, pipeMode, MaxInstances, BufferSize, BufferSize, 0, &attributes);
        }

        if (handle.IsInvalid)
        {
            var error = Marshal.GetLastPInvokeError();
            handle.Dispose();
            throw new IOException(
                $"Cannot create the secrets pipe \\\\.\\pipe\\{name}" +
                (firstInstance ? " (does another process already own the name?)" : string.Empty) + ".",
                new Win32Exception(error));
        }

        return new NamedPipeServerStream(PipeDirection.InOut, isAsync: true, isConnected: false, handle);
    }

    /// <summary>
    /// The connected client's Windows user, read from its token while impersonating it. Null when
    /// the token cannot be read. <paramref name="fromNetwork"/> is true when the token carries
    /// the NETWORK group.
    /// </summary>
    public static SecurityIdentifier? GetClientUser(NamedPipeServerStream pipe, out bool fromNetwork)
    {
        SecurityIdentifier? user = null;
        var network = false;
        try
        {
            pipe.RunAsClient(() =>
            {
                // ifImpersonating: null unless this thread really runs as the client; never falls
                // back to the service's own token.
                using var identity = WindowsIdentity.GetCurrent(ifImpersonating: true);
                if (identity is null || identity.IsAnonymous)
                {
                    return;
                }

                user = identity.User;
                network = identity.Groups?.Any(g => NetworkSid.Equals(g)) ?? true;
            });
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or SecurityException)
        {
            // The client did not allow identification (for example an anonymous connection).
            user = null;
        }

        fromNetwork = network;
        return user;
    }

    /// <summary>The user that owns the pipe the client is connected to (set by the server).</summary>
    public static SecurityIdentifier? GetPipeOwner(NamedPipeClientStream pipe) =>
        pipe.GetAccessControl().GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;

    /// <summary>Process id of the server end of a connected pipe.</summary>
    public static int GetServerProcessId(PipeStream pipe) =>
        GetNamedPipeServerProcessId(pipe.SafePipeHandle, out var processId)
            ? (int)processId
            : throw new Win32Exception(Marshal.GetLastPInvokeError());

    /// <summary>Process id of a running Windows service, or null when it is not installed or not running.</summary>
    public static int? GetServiceProcessId(string serviceName)
    {
        using var manager = OpenSCManager(null, null, ScManagerConnect);
        if (manager.IsInvalid)
        {
            return null;
        }

        using var service = OpenService(manager, serviceName, ServiceQueryStatus);
        if (service.IsInvalid)
        {
            return null;
        }

        if (!QueryServiceStatusEx(service, ScStatusProcessInfo, out var status, (uint)Marshal.SizeOf<ServiceStatusProcess>(), out _))
        {
            return null;
        }

        return status.CurrentState == ServiceRunning && status.ProcessId != 0 ? (int)status.ProcessId : null;
    }

    /// <summary>SID of the virtual account <c>NT SERVICE\{serviceName}</c>, or null when the service does not exist.</summary>
    public static SecurityIdentifier? GetServiceAccountSid(string serviceName)
    {
        try
        {
            return (SecurityIdentifier)new NTAccount("NT SERVICE", serviceName).Translate(typeof(SecurityIdentifier));
        }
        catch (IdentityNotMappedException)
        {
            return null;
        }
    }

    private const uint ScManagerConnect = 0x0001;
    private const uint ServiceQueryStatus = 0x0004;
    private const int ScStatusProcessInfo = 0;
    private const uint ServiceRunning = 0x00000004;

    [StructLayout(LayoutKind.Sequential)]
    private unsafe struct SecurityAttributes
    {
        public uint Length;
        public void* SecurityDescriptor;
        public int InheritHandle;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ServiceStatusProcess
    {
        public uint ServiceType;
        public uint CurrentState;
        public uint ControlsAccepted;
        public uint Win32ExitCode;
        public uint ServiceSpecificExitCode;
        public uint CheckPoint;
        public uint WaitHint;
        public uint ProcessId;
        public uint ServiceFlags;
    }

    private sealed class SafeServiceHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public SafeServiceHandle()
            : base(ownsHandle: true)
        {
        }

        protected override bool ReleaseHandle() => CloseServiceHandle(handle);
    }

    [LibraryImport("kernel32.dll", EntryPoint = "CreateNamedPipeW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    private static unsafe partial SafePipeHandle CreateNamedPipe(
        string name,
        uint openMode,
        uint pipeMode,
        uint maxInstances,
        uint outBufferSize,
        uint inBufferSize,
        uint defaultTimeout,
        SecurityAttributes* securityAttributes);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint serverProcessId);

    [LibraryImport("advapi32.dll", EntryPoint = "OpenSCManagerW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    private static partial SafeServiceHandle OpenSCManager(string? machineName, string? databaseName, uint desiredAccess);

    [LibraryImport("advapi32.dll", EntryPoint = "OpenServiceW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    private static partial SafeServiceHandle OpenService(SafeServiceHandle manager, string serviceName, uint desiredAccess);

    [LibraryImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool QueryServiceStatusEx(
        SafeServiceHandle service, int infoLevel, out ServiceStatusProcess buffer, uint bufferSize, out uint bytesNeeded);

    [LibraryImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseServiceHandle(IntPtr handle);
}
