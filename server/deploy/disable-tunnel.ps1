#Requires -Version 5.1
<#
.SYNOPSIS
    The off switch: takes the Spundee server off the internet (Tailscale Funnel and Cloudflare Tunnel).

.DESCRIPTION
    Turns Funnel off for port 443 when the tailscale CLI exists, and stops and disables the
    cloudflared service when it exists, so the tunnel stays off after a reboot. The Spundee
    service keeps running on localhost; nothing else changes. Run it in an elevated PowerShell.

    To publish again: enable-funnel.ps1, or for Cloudflare
    "Set-Service cloudflared -StartupType Automatic; Start-Service cloudflared".

.EXAMPLE
    .\server\deploy\disable-tunnel.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$CloudflaredServiceName = 'cloudflared'
)

$ErrorActionPreference = 'Stop'
$found = $false

$tailscale = Get-Command tailscale -ErrorAction SilentlyContinue
if ($tailscale) {
    $found = $true
    if ($PSCmdlet.ShouldProcess('Tailscale Funnel', 'tailscale funnel --https=443 off')) {
        & $tailscale.Source funnel --https=443 off
        if ($LASTEXITCODE -ne 0) {
            # Also fails when Funnel was not on; show what is still published.
            Write-Warning 'tailscale funnel off returned an error. Current state:'
        }
        & $tailscale.Source funnel status
    }
}

$cloudflared = Get-Service -Name $CloudflaredServiceName -ErrorAction SilentlyContinue
if ($cloudflared) {
    $found = $true
    if ($PSCmdlet.ShouldProcess($CloudflaredServiceName, 'Stop and disable the service')) {
        Stop-Service -Name $CloudflaredServiceName -Force
        Set-Service -Name $CloudflaredServiceName -StartupType Disabled
        Write-Output "$CloudflaredServiceName stopped and disabled."
    }
}

if (-not $found) {
    Write-Output 'Neither the tailscale CLI nor the cloudflared service was found; nothing is published by this machine.'
}
