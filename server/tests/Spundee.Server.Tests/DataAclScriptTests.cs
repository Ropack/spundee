using System.Diagnostics;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;

namespace Spundee.Server.Tests;

/// <summary>
/// Runs deploy/set-data-acl.ps1 against a temporary folder, with the current user standing in
/// for the service account, and checks the resulting ACL. Windows only.
/// </summary>
public sealed class DataAclScriptTests : IDisposable
{
    private readonly string _parent = Path.Combine(Path.GetTempPath(), "spundee-acl-" + Guid.NewGuid().ToString("N"));

    [Fact]
    public async Task Script_leaves_only_system_administrators_and_the_account()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("The data folder ACL script is Windows only.");
            return;
        }

        await RunAndAssertAsync();
    }

    [SupportedOSPlatform("windows")]
    private async Task RunAndAssertAsync()
    {
        var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var administrators = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        var dataDir = Path.Combine(_parent, "server");
        var existingFile = Path.Combine(dataDir, "blobs", "ab", "existing.bin");
        Directory.CreateDirectory(Path.GetDirectoryName(existingFile)!);
        await File.WriteAllTextAsync(existingFile, "x", TestContext.Current.CancellationToken);

        var account = WindowsIdentity.GetCurrent().User!;

        // Run it twice: the second run must leave the same ACL.
        await RunScriptAsync(dataDir, account);
        await RunScriptAsync(dataDir, account);

        var folderAcl = new DirectoryInfo(dataDir).GetAccessControl();
        Assert.True(folderAcl.AreAccessRulesProtected, "Inheritance from the parent must be removed.");
        var rules = folderAcl.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToList();
        Assert.All(rules, r => Assert.False(r.IsInherited));
        Assert.All(rules, r => Assert.Equal(AccessControlType.Allow, r.AccessControlType));
        Assert.All(rules, r => Assert.Equal(
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, r.InheritanceFlags));
        Assert.Equal(
            new[] { system, administrators, account }.Select(s => s.Value).Order(),
            rules.Select(r => r.IdentityReference.Value).Distinct().Order());
        Assert.All(
            rules.Where(r => r.IdentityReference.Equals(system) || r.IdentityReference.Equals(administrators)),
            r => Assert.Equal(FileSystemRights.FullControl, r.FileSystemRights & FileSystemRights.FullControl));
        var accountRights = rules.Where(r => r.IdentityReference.Equals(account))
            .Aggregate((FileSystemRights)0, (all, r) => all | r.FileSystemRights);
        Assert.Equal(FileSystemRights.Modify, accountRights & FileSystemRights.Modify);
        Assert.NotEqual(FileSystemRights.FullControl, accountRights & FileSystemRights.FullControl);

        // An existing file deep inside gets only the new inherited entries.
        var fileRules = new FileInfo(existingFile).GetAccessControl()
            .GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToList();
        Assert.Equal(
            new[] { system, administrators, account }.Select(s => s.Value).Order(),
            fileRules.Select(r => r.IdentityReference.Value).Distinct().Order());
    }

    [SupportedOSPlatform("windows")]
    private static async Task RunScriptAsync(string dataDir, SecurityIdentifier account)
    {
        var startInfo = new ProcessStartInfo("powershell.exe")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var arg in new[]
        {
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", FindScript(),
            "-DataDir", dataDir,
            "-Account", "*" + account.Value,
        })
        {
            startInfo.ArgumentList.Add(arg);
        }

        using var process = Process.Start(startInfo)!;
        var stdout = process.StandardOutput.ReadToEndAsync(TestContext.Current.CancellationToken);
        var stderr = process.StandardError.ReadToEndAsync(TestContext.Current.CancellationToken);
        await process.WaitForExitAsync(TestContext.Current.CancellationToken);
        Assert.True(process.ExitCode == 0, $"Script failed ({process.ExitCode}): {await stdout}{await stderr}");
    }

    private static string FindScript()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Combine(dir.FullName, "deploy", "set-data-acl.ps1");
            if (File.Exists(candidate))
            {
                return candidate;
            }
        }

        throw new FileNotFoundException("deploy/set-data-acl.ps1 not found above the test output folder.");
    }

    public void Dispose()
    {
        if (Directory.Exists(_parent))
        {
            Directory.Delete(_parent, recursive: true);
        }
    }
}
