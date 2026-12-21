#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Stops and removes the Spundee server Windows service.

.DESCRIPTION
    Removes the service and its event log source. Keeps the data folder
    (%PROGRAMDATA%\spundee\server: database and attachments). With -RemoveBinaries it also
    deletes the install folder.

.EXAMPLE
    .\server\deploy\uninstall-service.ps1 -RemoveBinaries
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'Spundee\Server'),
    [switch]$RemoveBinaries
)

$ErrorActionPreference = 'Stop'
$serviceName = 'SpundeeServer'

$service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if ($service) {
    if ($service.Status -ne 'Stopped') {
        Stop-Service -Name $serviceName
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    & sc.exe delete $serviceName | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "sc.exe delete failed with exit code $LASTEXITCODE." }
    Write-Host "Removed service $serviceName."
} else {
    Write-Host "Service $serviceName is not installed."
}

if ([System.Diagnostics.EventLog]::SourceExists($serviceName)) {
    Remove-EventLog -Source $serviceName
}

if ($RemoveBinaries -and (Test-Path $InstallDir)) {
    Remove-Item -Recurse -Force $InstallDir
    Write-Host "Removed $InstallDir."
}

Write-Host "Data kept in $(Join-Path $env:ProgramData 'spundee\server')."
