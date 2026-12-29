#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Points the Spundee server's nightly backup at a folder, optionally encrypted to the owner's
    backup key.

.DESCRIPTION
    - Creates the backup folder and gives it a least-privilege ACL (set-data-acl.ps1): SYSTEM and
      Administrators full control, the service account Modify, nothing inherited.
    - -ReaderSid additionally grants read access to one user, for example your own account when
      a cloud sync client (OneDrive, Google Drive) running as you must upload the folder.
    - -PublicKeyFile (from "Spundee.Server.exe backup keygen") is copied into the data folder,
      where the service can read it, and every backup file is then encrypted to it. Required for
      a cloud-synced folder. Never pass the private key: the script refuses it.
    - Stores the service settings Spundee__Backup__TargetPath and Spundee__Backup__PublicKeyFile
      (set-service-setting.ps1). Restart the service afterwards.

    Keep the PFX export of the Data Protection certificate and the backup private key outside
    the backup folder.

.EXAMPLE
    .\server\deploy\set-backup-target.ps1 -Path E:\SpundeeBackup
.EXAMPLE
    .\server\deploy\set-backup-target.ps1 -Path "$env:USERPROFILE\OneDrive\SpundeeBackup" `
        -PublicKeyFile E:\keys\spundee-backup-public.pem `
        -ReaderSid ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$PublicKeyFile,
    [string]$ReaderSid,
    [string]$ServiceName = 'SpundeeServer',
    [string]$DataDir = (Join-Path $env:ProgramData 'spundee\server')
)

$ErrorActionPreference = 'Stop'
$account = "NT SERVICE\$ServiceName"
$target = [System.IO.Path]::GetFullPath($Path)

& (Join-Path $PSScriptRoot 'set-data-acl.ps1') -DataDir $target -Account $account
if ($ReaderSid) {
    & icacls.exe $target /grant "*${ReaderSid}:(OI)(CI)RX" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls failed with exit code $LASTEXITCODE." }
}

& (Join-Path $PSScriptRoot 'set-service-setting.ps1') -ServiceName $ServiceName -Name Spundee__Backup__TargetPath -Value $target

if ($PublicKeyFile) {
    $pem = Get-Content -Raw -Path $PublicKeyFile
    if ($pem -match 'PRIVATE KEY') {
        throw 'This is a private key. Pass the public key (spundee-backup-public.pem); keep the private key away from the server and the backup.'
    }
    if ($pem -notmatch '-----BEGIN PUBLIC KEY-----') {
        throw 'Not a PEM public key.'
    }
    $installed = Join-Path $DataDir 'backup-public.pem'
    Copy-Item -Path $PublicKeyFile -Destination $installed -Force
    & (Join-Path $PSScriptRoot 'set-service-setting.ps1') -ServiceName $ServiceName -Name Spundee__Backup__PublicKeyFile -Value $installed
}

Write-Host "Backup target set to $target. Restart the service: Restart-Service $ServiceName"
