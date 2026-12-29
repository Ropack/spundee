#Requires -Version 5.1
<#
.SYNOPSIS
    Publishes the Spundee server on the internet through Tailscale Funnel (ADR-0021, exposure A).

.DESCRIPTION
    Reads this machine's Funnel name (<machine>.<tailnet>.ts.net) from "tailscale status",
    adds it to the service's AllowedHosts (the server answers 400 to any other Host), restarts
    the service and turns Funnel on for port 443, forwarding to http://127.0.0.1:<Port>.
    The Funnel setting persists across reboots until disable-tunnel.ps1 turns it off.

    Run it in an elevated PowerShell (Funnel on Windows and the service settings need it), after
    the one-time tailnet setup in docs/server-exposure.md (HTTPS certificates and the "funnel"
    node attribute). Everything on the server becomes reachable from the internet; only run it
    once authentication (TREK-26) is deployed.

    -WhatIf prints the steps without changing anything.

.EXAMPLE
    .\server\deploy\enable-funnel.ps1
.EXAMPLE
    .\server\deploy\enable-funnel.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [int]$Port = 5080,
    [string]$ServiceName = 'SpundeeServer'
)

$ErrorActionPreference = 'Stop'

$tailscale = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $tailscale) {
    throw 'The tailscale CLI was not found. Install Tailscale for Windows and sign in first (docs/server-exposure.md).'
}

$status = & $tailscale.Source status --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $status.Self) {
    throw 'tailscale status failed. Is Tailscale running and signed in?'
}
$publicName = ([string]$status.Self.DNSName).TrimEnd('.')
if (-not $publicName.EndsWith('.ts.net')) {
    throw "Unexpected Tailscale DNS name '$publicName'. Turn on MagicDNS for the tailnet."
}

$allowedHosts = "localhost;127.0.0.1;[::1];$publicName"
if ($PSCmdlet.ShouldProcess($ServiceName, "Set AllowedHosts=$allowedHosts and restart")) {
    & (Join-Path $PSScriptRoot 'set-service-setting.ps1') -Name AllowedHosts -Value $allowedHosts -ServiceName $ServiceName
    Restart-Service -Name $ServiceName
}

$target = "http://127.0.0.1:$Port"
if ($PSCmdlet.ShouldProcess("https://$publicName", "tailscale funnel --bg --https=443 $target")) {
    & $tailscale.Source funnel --bg --https=443 $target
    if ($LASTEXITCODE -ne 0) {
        throw 'tailscale funnel failed. Check that HTTPS certificates and the funnel node attribute are enabled for the tailnet.'
    }
    & $tailscale.Source funnel status
}

Write-Output "Public URL: https://$publicName/health"
Write-Output 'Turn it off with: .\server\deploy\disable-tunnel.ps1'
