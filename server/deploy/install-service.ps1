#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Publishes the Spundee server and installs (or updates) it as a Windows service.

.DESCRIPTION
    - Builds the web frontend (frontend/) with Node.js; -SkipFrontend leaves that out.
    - Publishes a framework-dependent Release build to the install folder. The machine needs the
      ASP.NET Core 10 runtime (the .NET 10 SDK includes it).
    - Creates the service "SpundeeServer" (automatic start, restart on failure) running as the
      virtual account "NT SERVICE\SpundeeServer", which has no password and no rights beyond
      what this script grants.
    - Sets a least-privilege ACL on the data folder (%PROGRAMDATA%\spundee\server), see
      set-data-acl.ps1: no inherited entries; SYSTEM and Administrators full control, the
      service account Modify. Owner: Administrators.
    - Records the Windows user running this script as the owner who may set secrets
      (service setting Spundee__Secrets__OwnerSid, see set-service-setting.ps1).
    - On the first install, creates the Data Protection certificate with
      new-dataprotection-certificate.ps1: it asks for a PFX export password and writes the
      export to -PfxPath (asked when not given). Keep that file and its password outside the
      backup folder. Restore on another machine: -ImportPfxPath imports an earlier export instead.
    - Stores the OAuth issuer, the server's public origin (service setting
      Spundee__Auth__Issuer), when -Issuer is given; the first install needs it, because the
      server does not start without one (server/README.md, Sign-in).
    - Registers the "SpundeeServer" event log source, starts the service and checks
      http://localhost:5080/health.

    Run it again to update: it stops the service, publishes over the old build and starts it.
    The server listens on localhost only; nothing here opens a firewall port or a tunnel.

.EXAMPLE
    # In an elevated PowerShell, from the repository root:
    .\server\deploy\install-service.ps1 -Issuer https://pc.tailnet.ts.net
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'Spundee\Server'),
    [string]$DataDir = (Join-Path $env:ProgramData 'spundee\server'),
    [string]$HealthUrl = 'http://localhost:5080/health',
    # Where the first install writes the certificate's PFX export (asked when needed and not given).
    [string]$PfxPath,
    # Restore: install the certificate from this earlier PFX export instead of creating one.
    [string]$ImportPfxPath,
    # The Windows user allowed to run "Spundee.Server.exe secrets set"; default: whoever runs this.
    [string]$OwnerSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value,
    # The server's public origin (OAuth issuer), for example https://pc.tailnet.ts.net. Needed on
    # the first install; later runs keep the stored value unless a new one is given.
    [string]$Issuer,
    # Publish without building the web frontend (no Node.js on this machine).
    [switch]$SkipFrontend
)

$ErrorActionPreference = 'Stop'
$serviceName = 'SpundeeServer'
$account = "NT SERVICE\$serviceName"
$project = Join-Path $PSScriptRoot '..\src\Spundee.Server\Spundee.Server.csproj'
$exe = Join-Path $InstallDir 'Spundee.Server.exe'

$existing = Get-Service -Name $serviceName -ErrorAction SilentlyContinue

# Check before changing anything: the server does not start without an OAuth issuer.
$storedSettings = @((Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName" -Name Environment -ErrorAction SilentlyContinue).Environment)
if (-not $Issuer -and -not ($storedSettings | Where-Object { $_ -like 'Spundee__Auth__Issuer=*' })) {
    throw 'No OAuth issuer is set. Run this script with -Issuer https://<your public name> (see server/README.md, Sign-in).'
}

# The web frontend goes into the server's wwwroot, which the publish below takes along. Built
# before the service stops, so a failed build changes nothing.
if (-not $SkipFrontend) {
    if (-not (Get-Command corepack -ErrorAction SilentlyContinue)) {
        throw 'Building the web frontend needs Node.js 24 with corepack (see frontend/README.md). Use -SkipFrontend to install without it.'
    }
    Write-Host 'Building the web frontend...'
    $env:COREPACK_ENABLE_DOWNLOAD_PROMPT = '0'
    Push-Location (Join-Path $PSScriptRoot '..\..\frontend')
    try {
        & corepack pnpm install --frozen-lockfile
        if ($LASTEXITCODE -ne 0) { throw "pnpm install failed with exit code $LASTEXITCODE." }
        & corepack pnpm build
        if ($LASTEXITCODE -ne 0) { throw "pnpm build failed with exit code $LASTEXITCODE." }
    } finally {
        Pop-Location
    }
}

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

# The owner who may set secrets over the local pipe.
& (Join-Path $PSScriptRoot 'set-service-setting.ps1') -Name 'Spundee__Secrets__OwnerSid' -Value $OwnerSid -ServiceName $serviceName

# The OAuth issuer (public origin); the server refuses to start without it.
if ($Issuer) {
    & (Join-Path $PSScriptRoot 'set-service-setting.ps1') -Name 'Spundee__Auth__Issuer' -Value $Issuer -ServiceName $serviceName
}

# The Data Protection certificate, once (renewal: new-dataprotection-certificate.ps1 -Renew).
$serviceKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$serviceName"
$environment = @((Get-ItemProperty -Path $serviceKey -Name Environment -ErrorAction SilentlyContinue).Environment)
if (-not ($environment | Where-Object { $_ -like 'Spundee__DataProtection__CertificateThumbprint=*' })) {
    if ($ImportPfxPath) {
        Write-Host 'No Data Protection certificate yet: importing it from the PFX export.'
        & (Join-Path $PSScriptRoot 'import-dataprotection-certificate.ps1') -PfxPath $ImportPfxPath -Account $account -ServiceName $serviceName
    } else {
        Write-Host 'No Data Protection certificate yet: creating it and its PFX export.'
        if (-not $PfxPath) {
            $PfxPath = Read-Host -Prompt 'Path for the PFX export (for example on a USB stick; NOT in the backup folder)'
        }
        & (Join-Path $PSScriptRoot 'new-dataprotection-certificate.ps1') -PfxPath $PfxPath -Account $account -ServiceName $serviceName
    }
}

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
