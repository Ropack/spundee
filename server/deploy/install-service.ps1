#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Publishes the Spundee server and installs (or updates) it as a Windows service.

.DESCRIPTION
    - Publishes a framework-dependent Release build to the install folder. The machine needs the
      ASP.NET Core 10 runtime (the .NET 10 SDK includes it).
    - Creates the service "SpundeeServer" (automatic start, restart on failure) running as the
      virtual account "NT SERVICE\SpundeeServer", which has no password and no rights beyond
      what this script grants.
    - Sets a least-privilege ACL on the data folder (%PROGRAMDATA%\spundee\server), see
      set-data-acl.ps1: no inherited entries; SYSTEM and Administrators full control, the
      service account Modify. Owner: Administrators.
    - Registers the "SpundeeServer" event log source, starts the service and checks
      http://localhost:5080/health.

    Run it again to update: it stops the service, publishes over the old build and starts it.
    The server listens on localhost only; nothing here opens a firewall port or a tunnel.

.EXAMPLE
    # In an elevated PowerShell, from the repository root:
    .\server\deploy\install-service.ps1
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'Spundee\Server'),
    [string]$DataDir = (Join-Path $env:ProgramData 'spundee\server'),
    [string]$HealthUrl = 'http://localhost:5080/health'
)

$ErrorActionPreference = 'Stop'
$serviceName = 'SpundeeServer'
$account = "NT SERVICE\$serviceName"
$project = Join-Path $PSScriptRoot '..\src\Spundee.Server\Spundee.Server.csproj'
$exe = Join-Path $InstallDir 'Spundee.Server.exe'

$existing = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if ($existing -and $existing.Status -ne 'Stopped') {
    Write-Host "Stopping $serviceName..."
    Stop-Service -Name $serviceName
    $existing.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
}

Write-Host "Publishing to $InstallDir..."
& dotnet publish $project -c Release -r win-x64 --self-contained false -o $InstallDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }

if (-not $existing) {
    Write-Host "Creating service $serviceName..."
    New-Service -Name $serviceName `
        -BinaryPathName "`"$exe`"" `
        -DisplayName 'Spundee server' `
        -Description 'Spundee personal finance server (localhost only).' `
        -StartupType Automatic | Out-Null
    # A virtual service account: no password, its own identity for file ACLs.
    & sc.exe config $serviceName obj= $account | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "sc.exe config failed with exit code $LASTEXITCODE." }
}

# Restart after a crash: after 1 minute, three times; the failure count resets after a day.
& sc.exe failure $serviceName reset= 86400 actions= restart/60000/restart/60000/restart/60000 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "sc.exe failure failed with exit code $LASTEXITCODE." }

if (-not [System.Diagnostics.EventLog]::SourceExists($serviceName)) {
    New-EventLog -LogName Application -Source $serviceName
}

# Least-privilege ACL on every run, so an update also fixes an older folder: only SYSTEM,
# Administrators and the service account; nothing inherited from C:\ProgramData.
& (Join-Path $PSScriptRoot 'set-data-acl.ps1') -DataDir $DataDir -Account $account
# Administrators own the folder, not the user who ran this script.
& icacls.exe $DataDir /setowner '*S-1-5-32-544' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls /setowner failed with exit code $LASTEXITCODE." }

Write-Host "Starting $serviceName..."
Start-Service -Name $serviceName

$deadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Seconds 1
    try {
        $response = Invoke-WebRequest -Uri $HealthUrl -UseBasicParsing -TimeoutSec 5
        if ($response.StatusCode -eq 200) {
            Write-Host "Healthy: $HealthUrl answered 200."
            return
        }
    } catch {
        # Not up yet.
    }
} while ((Get-Date) -lt $deadline)

throw "The service did not answer $HealthUrl within 30 seconds. See the Application event log, source $serviceName."
