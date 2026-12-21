using System.Diagnostics;

namespace Spundee.Server.Tests;

/// <summary>
/// Every deploy script parses in Windows PowerShell 5.1, including the ones that need an elevated
/// shell (install-service.ps1) and so are not run by the tests. Windows only.
/// </summary>
public sealed class DeployScriptSyntaxTests
{
    [Fact]
    public async Task Every_deploy_script_parses()
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Skip("Windows PowerShell is Windows only.");
            return;
        }

        var deploy = FindDeployFolder();
        var scripts = Directory.GetFiles(deploy, "*.ps1");
        Assert.NotEmpty(scripts);

        const string check = """
            $failed = $false
            foreach ($file in Get-ChildItem -Path $args[0] -Filter *.ps1) {
                $errors = $null
                [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors) | Out-Null
                foreach ($e in $errors) { Write-Output "$($file.Name):$($e.Extent.StartLineNumber): $($e.Message)"; $failed = $true }
            }
            if ($failed) { exit 1 }
            """;
        var startInfo = new ProcessStartInfo("powershell.exe")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", "& {" + check + "}", deploy })
        {
            startInfo.ArgumentList.Add(arg);
        }

        using var process = Process.Start(startInfo)!;
        var stdout = process.StandardOutput.ReadToEndAsync(TestContext.Current.CancellationToken);
        var stderr = process.StandardError.ReadToEndAsync(TestContext.Current.CancellationToken);
        await process.WaitForExitAsync(TestContext.Current.CancellationToken);
        Assert.True(process.ExitCode == 0, $"Parse errors: {await stdout}{await stderr}");
    }

    private static string FindDeployFolder()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Combine(dir.FullName, "deploy");
            if (File.Exists(Path.Combine(candidate, "install-service.ps1")))
            {
                return candidate;
            }
        }

        throw new DirectoryNotFoundException("deploy/ not found above the test output folder.");
    }
}
