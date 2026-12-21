#Requires -Version 5.1
<#
.SYNOPSIS
    Creates the Spundee server's Data Protection certificate, makes the owner's PFX export and
    installs it for the service with a non-exportable private key.

.DESCRIPTION
    The Data Protection key ring (which encrypts every server secret) is protected with this
    certificate (ADR-0021, Secrets). Steps:

    1. Creates a self-signed RSA 3072 certificate (10 years) in the store with an exportable
       private key (Microsoft Software Key Storage Provider).
    2. Exports it to -PfxPath, encrypted with AES-256 and a password the owner types at a hidden
       prompt (twice). KEEP THIS FILE AND ITS PASSWORD outside the backup folder, for example in
       the password manager: without them a restore on another machine loses the secrets.
    3. Deletes the certificate and its key from the store and imports the PFX again with a
       non-exportable key, grants the service account read access to it and points the service
       at it (import-dataprotection-certificate.ps1).

    Renewal: run it again with -Renew before the certificate expires. The new certificate
    becomes current; the old one stays in the store and in the service settings
    (PreviousCertificateThumbprints) so keys protected with it still decrypt. Do not delete the
    old certificate while the key ring has keys protected by it.

    Needs an elevated PowerShell, and the service must exist (install-service.ps1 creates it and
    runs this script when no certificate is set up yet).

.EXAMPLE
    .\server\deploy\new-dataprotection-certificate.ps1 -PfxPath "$env:USERPROFILE\Documents\spundee-dataprotection.pfx"
.EXAMPLE
    .\server\deploy\new-dataprotection-certificate.ps1 -PfxPath E:\spundee-dataprotection-2036.pfx -Renew
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PfxPath,
    [switch]$Renew,
    [System.Security.SecureString]$PfxPassword,
    [string]$Account = 'NT SERVICE\SpundeeServer',
    [string]$ServiceName = 'SpundeeServer',
    [ValidateSet('LocalMachine', 'CurrentUser')][string]$CertStoreLocation = 'LocalMachine',
    [string]$RegistryKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName",
    [int]$ValidYears = 10
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $RegistryKey)) {
    throw "Registry key $RegistryKey not found. Install the service first (install-service.ps1)."
}

$configured = @((Get-ItemProperty -Path $RegistryKey -Name Environment -ErrorAction SilentlyContinue).Environment) |
    Where-Object { $_ -like 'Spundee__DataProtection__CertificateThumbprint=*' }
if ($configured -and -not $Renew) {
    throw "A Data Protection certificate is already set up ($configured). Use -Renew to replace it."
}
if (Test-Path -LiteralPath $PfxPath) {
    throw "$PfxPath already exists; choose a new file name so no earlier export is overwritten."
}

if (-not $PfxPassword) {
    $PfxPassword = Read-Host -AsSecureString -Prompt 'New password for the PFX export (store it in your password manager)'
    $again = Read-Host -AsSecureString -Prompt 'Type the password again'
    $plainA = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($PfxPassword)
    $plainB = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($again)
    try {
        $same = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($plainA) -ceq [Runtime.InteropServices.Marshal]::PtrToStringBSTR($plainB)
        $long = $PfxPassword.Length -ge 12
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($plainA)
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($plainB)
    }
    if (-not $same) { throw 'The passwords differ; nothing was created.' }
    if (-not $long) { throw 'Use a password of at least 12 characters; nothing was created.' }
}

# 1. Create, exportable for the one export below.
$cert = New-SelfSignedCertificate `
    -Subject 'CN=Spundee Server Data Protection' `
    -FriendlyName "Spundee server Data Protection $(Get-Date -Format yyyy-MM-dd)" `
    -CertStoreLocation "Cert:\$CertStoreLocation\My" `
    -Provider 'Microsoft Software Key Storage Provider' `
    -KeyAlgorithm RSA -KeyLength 3072 `
    -KeyUsage KeyEncipherment, DataEncipherment `
    -KeyExportPolicy Exportable `
    -NotAfter (Get-Date).AddYears($ValidYears)
$storePath = "Cert:\$CertStoreLocation\My\$($cert.Thumbprint)"

try {
    # 2. The owner's export.
    Export-PfxCertificate -Cert $storePath -FilePath $PfxPath -Password $PfxPassword -CryptoAlgorithmOption AES256_SHA256 | Out-Null
} finally {
    # 3a. Remove the exportable key whatever happened.
    Remove-Item -Path $storePath -DeleteKey
}
Write-Host "PFX export written to $PfxPath. Keep it and its password outside the backup folder."

# 3b. Install from the export with a non-exportable key.
& (Join-Path $PSScriptRoot 'import-dataprotection-certificate.ps1') `
    -PfxPath $PfxPath -PfxPassword $PfxPassword -Account $Account -ServiceName $ServiceName `
    -CertStoreLocation $CertStoreLocation -RegistryKey $RegistryKey
