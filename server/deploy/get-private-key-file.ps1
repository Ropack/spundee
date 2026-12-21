#Requires -Version 5.1
<#
.SYNOPSIS
    Prints the path of the file that holds a certificate's private key (CNG or legacy CryptoAPI).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
    [ValidateSet('LocalMachine', 'CurrentUser')][string]$CertStoreLocation = 'LocalMachine'
)

$ErrorActionPreference = 'Stop'

$key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
if (-not $key) { throw "Certificate $($Certificate.Thumbprint) has no RSA private key." }

if ($key -is [System.Security.Cryptography.RSACng]) {
    $name = $key.Key.UniqueName
    $folders = if ($CertStoreLocation -eq 'LocalMachine') {
        @(Join-Path $env:ProgramData 'Microsoft\Crypto\Keys')
    } else {
        @(Join-Path $env:APPDATA 'Microsoft\Crypto\Keys')
    }
} else {
    $name = $key.CspKeyContainerInfo.UniqueKeyContainerName
    $folders = if ($CertStoreLocation -eq 'LocalMachine') {
        @(Join-Path $env:ProgramData 'Microsoft\Crypto\RSA\MachineKeys')
    } else {
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        @(Join-Path $env:APPDATA "Microsoft\Crypto\RSA\$sid")
    }
}

foreach ($folder in $folders) {
    $path = Join-Path $folder $name
    if (Test-Path -LiteralPath $path) {
        return $path
    }
}
throw "Private key file $name of certificate $($Certificate.Thumbprint) not found in $($folders -join ', ')."
