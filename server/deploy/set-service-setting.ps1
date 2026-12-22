#Requires -Version 5.1
<#
.SYNOPSIS
    Sets (or removes) one configuration value of the Spundee server Windows service.

.DESCRIPTION
    The service reads its machine-specific settings from environment variables stored in the
    service's registry key (value "Environment", one NAME=VALUE per line), so they survive
    every publish of appsettings.json. Names use the .NET form with double underscores, for
    example Spundee__DataProtection__CertificateThumbprint.

    Only non-secret values belong here (thumbprints, SIDs). Secrets go through
    "Spundee.Server.exe secrets set <name>".

    Writing under HKLM needs an elevated PowerShell. -RegistryKey exists for tests.

.EXAMPLE
    .\server\deploy\set-service-setting.ps1 -Name Spundee__Secrets__OwnerSid -Value S-1-5-21-...
.EXAMPLE
    .\server\deploy\set-service-setting.ps1 -Name Spundee__Secrets__OwnerSid -Remove
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_]+$')][string]$Name,
    [string]$Value,
    [switch]$Remove,
    [string]$ServiceName = 'SpundeeServer',
    [string]$RegistryKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
)

$ErrorActionPreference = 'Stop'

if (-not $Remove -and [string]::IsNullOrEmpty($Value)) {
    throw 'Give -Value, or -Remove to delete the setting.'
}
if ($Value -match '[\r\n]') {
    throw 'A setting value must be one line.'
}
if (-not (Test-Path $RegistryKey)) {
    throw "Registry key $RegistryKey not found. Is the $ServiceName service installed?"
}

$current = @((Get-ItemProperty -Path $RegistryKey -Name Environment -ErrorAction SilentlyContinue).Environment)
$kept = @($current | Where-Object { $_ -and -not $_.StartsWith("$Name=", [StringComparison]::OrdinalIgnoreCase) })
if (-not $Remove) {
    $kept += "$Name=$Value"
}

if ($kept.Count -eq 0) {
    Remove-ItemProperty -Path $RegistryKey -Name Environment -ErrorAction SilentlyContinue
} else {
    New-ItemProperty -Path $RegistryKey -Name Environment -PropertyType MultiString -Value ([string[]]$kept) -Force | Out-Null
}
