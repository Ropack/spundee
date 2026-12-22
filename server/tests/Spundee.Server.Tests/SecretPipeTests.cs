using System.IO.Pipes;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

/// <summary>
/// The local secrets pipe end to end: the command's client against the running server. The test
/// process is both the server's user and the owner here.
/// </summary>
public sealed class SecretPipeTests
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Set_through_the_pipe_stores_the_secret()
    {
        await using var factory = await StartAsync();

        var (status, message) = await new SecretPipeClient(factory.PipeName)
            .SetAsync("market.api-key", Encoding.UTF8.GetBytes("pipe-value"), Ct);

        Assert.Equal(SecretPipeStatus.Ok, status);
        Assert.DoesNotContain("pipe-value", message, StringComparison.Ordinal);
        Assert.Equal("pipe-value", await SecretStoreTests.GetAsync(factory, "market.api-key"));
    }

    [Fact]
    public async Task Pipe_serves_one_request_after_another()
    {
        await using var factory = await StartAsync();
        var client = new SecretPipeClient(factory.PipeName);

        for (var i = 0; i < 3; i++)
        {
            var (status, _) = await client.SetAsync($"n{i}", Encoding.UTF8.GetBytes($"v{i}"), Ct);
            Assert.Equal(SecretPipeStatus.Ok, status);
        }

        Assert.Equal("v2", await SecretStoreTests.GetAsync(factory, "n2"));
    }

    [Theory]
    [InlineData(2)] // a "get" would be operation 2: there is none
    [InlineData(0)]
    [InlineData(255)]
    public async Task Pipe_accepts_no_operation_but_set(byte operation)
    {
        await using var factory = await StartAsync();
        var request = new byte[] { (byte)'S', (byte)'P', (byte)'S', (byte)'1', operation, 1, (byte)'a', 0, 0, 0, 0 };

        var (status, _) = await SendRawAsync(factory.PipeName, request);

        Assert.Equal(SecretPipeStatus.InvalidRequest, status);
    }

    [Fact]
    public async Task Pipe_rejects_an_invalid_name_and_an_oversized_value()
    {
        await using var factory = await StartAsync();

        var badName = new byte[] { (byte)'S', (byte)'P', (byte)'S', (byte)'1', 1, 3, (byte)'A', (byte)'/', (byte)'b', 1, 0, 0, 0, (byte)'x' };
        Assert.Equal(SecretPipeStatus.InvalidRequest, (await SendRawAsync(factory.PipeName, badName)).Status);

        var tooLong = BitConverter.GetBytes(SecretRules.MaxValueBytes + 1);
        var oversized = new byte[] { (byte)'S', (byte)'P', (byte)'S', (byte)'1', 1, 1, (byte)'a' }.Concat(tooLong).ToArray();
        Assert.Equal(SecretPipeStatus.InvalidRequest, (await SendRawAsync(factory.PipeName, oversized)).Status);

        var garbage = "GET /secrets HTTP/1.1\r\n\r\n"u8.ToArray();
        Assert.Equal(SecretPipeStatus.InvalidRequest, (await SendRawAsync(factory.PipeName, garbage)).Status);

        Assert.Null(await SecretStoreTests.GetAsync(factory, "a"));
    }

    [Fact]
    public async Task Windows_caller_that_hides_its_identity_is_not_allowed()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("Token impersonation levels are Windows only.");
            return;
        }

        await using var factory = await StartAsync();
        var request = new byte[] { (byte)'S', (byte)'P', (byte)'S', (byte)'1', 1, 1, (byte)'a', 1, 0, 0, 0, (byte)'x' };

        var (status, _) = await SendRawAsync(factory.PipeName, request, TokenImpersonationLevel.Anonymous);

        Assert.Equal(SecretPipeStatus.NotAllowed, status);
        Assert.Null(await SecretStoreTests.GetAsync(factory, "a"));
    }

    [Fact]
    public async Task Client_without_the_server_reports_a_timeout()
    {
        var client = new SecretPipeClient(SpundeeServerFactory.NewPipeName());
        await Assert.ThrowsAsync<TimeoutException>(() => client.SetAsync("a", "v"u8.ToArray(), Ct));
    }

    [Fact]
    public async Task Server_does_not_use_a_pipe_someone_created_first()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("FILE_FLAG_FIRST_PIPE_INSTANCE is Windows only; the container has one user.");
            return;
        }

        var pipeName = SpundeeServerFactory.NewPipeName();
        // The squatter allows more instances, so only FILE_FLAG_FIRST_PIPE_INSTANCE stops the server.
        await using var squatter = new NamedPipeServerStream(
            pipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        await using var factory = new SpundeeServerFactory(pipeName: pipeName);

        var listener = factory.Services.GetRequiredService<SecretPipeListener>();
        await Assert.ThrowsAnyAsync<IOException>(() => listener.Listening.WaitAsync(TimeSpan.FromSeconds(10), Ct));

        // The server itself keeps running.
        using var client = factory.CreateClient();
        Assert.True((await client.GetAsync(new Uri("/health", UriKind.Relative), Ct)).IsSuccessStatusCode);
    }

    [Fact]
    public async Task Invalid_owner_sid_disables_the_pipe_but_not_the_server()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("The owner SID is used on Windows only.");
            return;
        }

        await using var factory = new SpundeeServerFactory(
            settings: new Dictionary<string, string> { ["Spundee:Secrets:OwnerSid"] = "not-a-sid" });

        var listener = factory.Services.GetRequiredService<SecretPipeListener>();
        var exception = await Assert.ThrowsAsync<ArgumentException>(
            () => listener.Listening.WaitAsync(TimeSpan.FromSeconds(10), Ct));
        Assert.Contains("OwnerSid", exception.Message, StringComparison.Ordinal);

        await Task.Delay(200, Ct);
        using var client = factory.CreateClient();
        Assert.True((await client.GetAsync(new Uri("/health", UriKind.Relative), Ct)).IsSuccessStatusCode);
    }

    [Fact]
    public async Task Client_sends_nothing_to_a_pipe_server_that_is_not_the_service()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("The server check of the command is Windows only (Unix uses CurrentUserOnly).");
            return;
        }

        await RunSquatterCheckAsync();
    }

    [SupportedOSPlatform("windows")]
    private static async Task RunSquatterCheckAsync()
    {
        var pipeName = SpundeeServerFactory.NewPipeName();
        await using var squatter = new NamedPipeServerStream(
            pipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        var accepted = squatter.WaitForConnectionAsync(Ct);

        // As seen by the owner when another user created the pipe: the owner is not the
        // command's user, and no "SpundeeServerMissing" service exists, so nothing is sent.
        var owner = new SecurityIdentifier("S-1-5-21-1-2-3-1001");
        var client = new SecretPipeClient(pipeName, pipe =>
            SecretPipeClient.VerifyWindowsServer(pipe, "SpundeeServerMissing", owner));

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => client.SetAsync("a", "squatted"u8.ToArray(), Ct));
        await accepted;
        var buffer = new byte[16];
        var read = await squatter.ReadAsync(buffer, Ct);
        Assert.Equal(0, read);
    }

    [Fact]
    public async Task Windows_pipe_denies_the_network_and_is_owned_by_the_server_user()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("Pipe ACLs are Windows only.");
            return;
        }

        await using var factory = await StartAsync();
        await AssertWindowsPipeSecurityAsync(factory.PipeName);
    }

    [SupportedOSPlatform("windows")]
    private static async Task AssertWindowsPipeSecurityAsync(string pipeName)
    {
        await using var pipe = new NamedPipeClientStream(
            ".", pipeName, WindowsPipes.ClientRights, PipeOptions.Asynchronous,
            TokenImpersonationLevel.Identification, HandleInheritability.None);
        await pipe.ConnectAsync(TimeSpan.FromSeconds(5), Ct);
        var security = pipe.GetAccessControl();
        using var self = WindowsIdentity.GetCurrent();

        Assert.Equal(self.User, security.GetOwner(typeof(SecurityIdentifier)));
        var rules = security.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<PipeAccessRule>().ToList();
        Assert.Contains(rules, r =>
            r.AccessControlType == AccessControlType.Deny
            && r.IdentityReference.Equals(WindowsPipes.NetworkSid)
            && r.PipeAccessRights.HasFlag(PipeAccessRights.FullControl));
        Assert.All(
            rules.Where(r => r.AccessControlType == AccessControlType.Allow),
            r => Assert.Equal(self.User, r.IdentityReference));
        Assert.Null(SecretPipeClient.VerifyServer(pipe));
    }

    [Fact]
    public void Windows_pipe_security_admits_the_owner_without_create_instance_rights()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("Pipe ACLs are Windows only.");
            return;
        }

        AssertOwnerRights();
    }

    [SupportedOSPlatform("windows")]
    private static void AssertOwnerRights()
    {
        var service = new SecurityIdentifier("S-1-5-80-1-2-3-4-5");
        var owner = new SecurityIdentifier("S-1-5-21-1-2-3-1001");
        var security = WindowsPipes.CreateSecurity(service, owner);

        var rules = security.GetAccessRules(true, false, typeof(SecurityIdentifier)).Cast<PipeAccessRule>().ToList();
        var ownerRule = Assert.Single(rules, r => r.IdentityReference.Equals(owner));
        Assert.Equal(AccessControlType.Allow, ownerRule.AccessControlType);
        Assert.False(ownerRule.PipeAccessRights.HasFlag(PipeAccessRights.CreateNewInstance));
        Assert.False(ownerRule.PipeAccessRights.HasFlag(PipeAccessRights.ChangePermissions));
        Assert.True(ownerRule.PipeAccessRights.HasFlag(PipeAccessRights.ReadData | PipeAccessRights.WriteData));
        Assert.Equal(service, security.GetOwner(typeof(SecurityIdentifier)));
        Assert.Equal(3, rules.Count);
    }

    private static async Task<SpundeeServerFactory> StartAsync()
    {
        var factory = new SpundeeServerFactory();
        await factory.Services.GetRequiredService<SecretPipeListener>().Listening.WaitAsync(TimeSpan.FromSeconds(10), Ct);
        return factory;
    }

    private static async Task<(SecretPipeStatus Status, string Message)> SendRawAsync(
        string pipeName, byte[] request, TokenImpersonationLevel level = TokenImpersonationLevel.Identification)
    {
        await using var pipe = OperatingSystem.IsWindows()
            ? new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous, level)
            : new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
        await pipe.ConnectAsync(TimeSpan.FromSeconds(5), Ct);
        await pipe.WriteAsync(request, Ct);
        await pipe.FlushAsync(Ct);
        return await SecretPipeProtocol.ReadResponseAsync(pipe, Ct);
    }
}
