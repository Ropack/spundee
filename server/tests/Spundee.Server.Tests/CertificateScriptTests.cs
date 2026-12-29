using System.Diagnostics;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Security.Principal;
using Microsoft.Win32;

namespace Spundee.Server.Tests;

/// <summary>
/// Runs deploy/new-dataprotection-certificate.ps1 (and through it the import script) against the
/// current user's certificate store and a registry key under HKCU, with the current user standing
/// in for the service account, then starts the server with the resulting settings. The real run
/// uses LocalMachine and the service's registry key, which need elevation. Windows only.
/// </summary>
public sealed class CertificateScriptTests : IDisposable
{
    private const string TestPassword = "test-only-password";

    private readonly string _folder = Path.Combine(Path.GetTempPath(), "spundee-cert-" + Guid.NewGuid().ToString("N"));
    private readonly string _registrySubKey = @"Software\SpundeeTests\" + Guid.NewGuid().ToString("N");

    [Fact]
    public async Task Create_renew_and_use_the_certificate_from_the_store()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("The certificate scripts are Windows only.");
            return;
        }

        await RunAsync();
    }

    [SupportedOSPlatform("windows")]
    private async Task RunAsync()
    {
        Directory.CreateDirectory(_folder);
        Registry.CurrentUser.CreateSubKey(_registrySubKey).Dispose();

        await RunScriptAsync(Path.Combine(_folder, "first.pfx"), renew: false);
        var first = ReadEnvironment();
        var firstThumbprint = first["Spundee__DataProtection__CertificateThumbprint"];
        Assert.Equal("CurrentUser", first["Spundee__DataProtection__CertificateStoreLocation"]);
        AssertInstalled(firstThumbprint);

        // Without -Renew a second run refuses to replace the certificate.
        await Assert.ThrowsAsync<InvalidOperationException>(() => RunScriptAsync(Path.Combine(_folder, "again.pfx"), renew: false));

        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        await using (var before = new SpundeeServerFactory(
            dataDirectory: dataDirectory, keepData: true, certificateFile: string.Empty, settings: StoreSettings(first)))
        {
            await SecretStoreTests.SetAsync(before, "renewal-check", "value-before-renewal");
        }

        await RunScriptAsync(Path.Combine(_folder, "second.pfx"), renew: true);
        var second = ReadEnvironment();
        var secondThumbprint = second["Spundee__DataProtection__CertificateThumbprint"];
        Assert.NotEqual(firstThumbprint, secondThumbprint);
        Assert.Equal(firstThumbprint, second["Spundee__DataProtection__PreviousCertificateThumbprints__0"]);
        AssertInstalled(secondThumbprint);

        await using var after = new SpundeeServerFactory(
            dataDirectory: dataDirectory, certificateFile: string.Empty, settings: StoreSettings(second));
        Assert.Equal("value-before-renewal", await SecretStoreTests.GetAsync(after, "renewal-check"));
    }

    /// <summary>The registry settings in configuration form (Name__Sub becomes Name:Sub).</summary>
    private static Dictionary<string, string> StoreSettings(Dictionary<string, string> environment) =>
        environment.ToDictionary(e => e.Key.Replace("__", ":", StringComparison.Ordinal), e => e.Value);

    [SupportedOSPlatform("windows")]
    private static void AssertInstalled(string thumbprint)
    {
        using var store = new X509Store(StoreName.My, StoreLocation.CurrentUser);
        store.Open(OpenFlags.ReadOnly);
        using var certificate = store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, false).Single();
        using var key = certificate.GetRSAPrivateKey();
        var cng = Assert.IsType<RSACng>(key);
        Assert.Equal(CngExportPolicies.None, cng.Key.ExportPolicy);
        Assert.ThrowsAny<CryptographicException>(() => certificate.Export(X509ContentType.Pkcs12, "x"));

        var keyFile = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Microsoft", "Crypto", "Keys", cng.Key.UniqueName!);
        using var self = WindowsIdentity.GetCurrent();
        var rules = new FileInfo(keyFile).GetAccessControl()
            .GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>();
        Assert.Contains(rules, r => r.IdentityReference.Equals(self.User)
            && r.AccessControlType == AccessControlType.Allow
            && r.FileSystemRights.HasFlag(FileSystemRights.Read));
    }

    [SupportedOSPlatform("windows")]
    private Dictionary<string, string> ReadEnvironment()
    {
        using var key = Registry.CurrentUser.OpenSubKey(_registrySubKey)!;
        var lines = key.GetValue("Environment") as string[] ?? [];
        return lines.Select(l => l.Split('=', 2)).ToDictionary(p => p[0], p => p[1]);
    }

    [SupportedOSPlatform("windows")]
    private async Task RunScriptAsync(string pfxPath, bool renew)
    {
        using var self = WindowsIdentity.GetCurrent();
        var script = $"""
            $ErrorActionPreference = 'Stop'
            $password = ConvertTo-SecureString '{TestPassword}' -AsPlainText -Force
            & '{FindScript("new-dataprotection-certificate.ps1")}' -PfxPath '{pfxPath}' -PfxPassword $password `
                -Account '*{self.User!.Value}' -CertStoreLocation CurrentUser `
                -RegistryKey 'HKCU:\{_registrySubKey}' {(renew ? "-Renew" : string.Empty)}
            """;
        var startInfo = new ProcessStartInfo("powershell.exe")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script })
        {
            startInfo.ArgumentList.Add(arg);
        }

        using var process = Process.Start(startInfo)!;
        var stdout = process.StandardOutput.ReadToEndAsync(TestContext.Current.CancellationToken);
        var stderr = process.StandardError.ReadToEndAsync(TestContext.Current.CancellationToken);
        await process.WaitForExitAsync(TestContext.Current.CancellationToken);
        if (process.ExitCode != 0)
        {
            throw new InvalidOperationException($"Script failed ({process.ExitCode}): {await stdout}{await stderr}");
        }
    }

    private static string FindScript(string name)
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Combine(dir.FullName, "deploy", name);
            if (File.Exists(candidate))
            {
                return candidate;
            }
        }

        throw new FileNotFoundException($"deploy/{name} not found above the test output folder.");
    }

    public void Dispose()
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        CleanUp();
    }

    [SupportedOSPlatform("windows")]
    private void CleanUp()
    {
        using (var key = Registry.CurrentUser.OpenSubKey(_registrySubKey))
        {
            var lines = key?.GetValue("Environment") as string[] ?? [];
            using var store = new X509Store(StoreName.My, StoreLocation.CurrentUser);
            store.Open(OpenFlags.ReadWrite);
            foreach (var thumbprint in lines.Where(l => l.Contains("Thumbprint", StringComparison.Ordinal)).Select(l => l.Split('=', 2)[1]))
            {
                foreach (var certificate in store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, false))
                {
                    using (certificate)
                    {
                        using (var rsa = certificate.GetRSAPrivateKey())
                        {
                            (rsa as RSACng)?.Key.Delete();
                        }

                        store.Remove(certificate);
                    }
                }
            }
        }

        Registry.CurrentUser.DeleteSubKeyTree(_registrySubKey, throwOnMissingSubKey: false);
        if (Directory.Exists(_folder))
        {
            Directory.Delete(_folder, recursive: true);
        }
    }
}
