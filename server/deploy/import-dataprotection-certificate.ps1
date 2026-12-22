#Requires -Version 5.1
<#
.SYNOPSIS
    Installs the Spundee server's Data Protection certificate from its PFX export and makes it
    the current certificate of the service.

.DESCRIPTION
    Used for a restore on another machine (or the move to hosting) and by
    new-dataprotection-certificate.ps1 after it made the export. Steps:

    1. Imports the PFX into LocalMachine\My with a NON-EXPORTABLE private key. The password is
       asked at a hidden prompt unless -PfxPassword is given.
    2. Grants the service account read access to the private key file, nobody else is added.
       Local administrators can still read the key (and so decrypt the key ring); that is
       accepted on a single-owner PC (ADR-0021).
    3. Sets the service setting Spundee__DataProtection__CertificateThumbprint to the imported
       certificate. A different certificate that was current before moves to
       Spundee__DataProtection__PreviousCertificateThumbprints__<n>, so keys it protected still
       decrypt (renewal).

    Needs an elevated PowerShell for LocalMachine. -CertStoreLocation CurrentUser and
    -RegistryKey exist for tests.

.EXAMPLE
    # Restore on a new machine, elevated, after install-service.ps1 created the service:
    .\server\deploy\import-dataprotection-certificate.ps1 -PfxPath E:\spundee-dataprotection.pfx
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PfxPath,
    [System.Security.SecureString]$PfxPassword,
    [string]$Account = 'NT SERVICE\SpundeeServer',
    [string]$ServiceName = 'SpundeeServer',
    [ValidateSet('LocalMachine', 'CurrentUser')][string]$CertStoreLocation = 'LocalMachine',
    [string]$RegistryKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
)

$ErrorActionPreference = 'Stop'
$settingPrefix = 'Spundee__DataProtection__'

if (-not (Test-Path -LiteralPath $PfxPath -PathType Leaf)) {
    throw "PFX file $PfxPath not found."
}
if (-not $PfxPassword) {
    $PfxPassword = Read-Host -AsSecureString -Prompt 'Password of the PFX export'
}

# 1. Import without -Exportable: the private key cannot be exported again from this store.
$cert = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation "Cert:\$CertStoreLocation\My" -Password $PfxPassword
if (-not $cert.HasPrivateKey) {
    throw 'The imported certificate has no private key.'
}
Write-Host "Imported certificate $($cert.Thumbprint) ($($cert.Subject)) into $CertStoreLocation\My, private key not exportable."

# 2. Private key ACL: read for the service account.
$keyFile = & (Join-Path $PSScriptRoot 'get-private-key-file.ps1') -Certificate $cert -CertStoreLocation $CertStoreLocation
& icacls.exe $keyFile /grant "${Account}:(R)" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls on the private key failed with exit code $LASTEXITCODE." }
Write-Host "Granted $Account read access to the private key."

# 3. Service settings: current thumbprint, earlier ones kept for decryption.
$environment = @((Get-ItemProperty -Path $RegistryKey -Name Environment -ErrorAction SilentlyContinue).Environment) |
    Where-Object { $_ }
$currentLine = $environment | Where-Object { $_ -like "${settingPrefix}CertificateThumbprint=*" } | Select-Object -First 1
$current = if ($currentLine) { $currentLine.Split('=', 2)[1] } else { $null }
$previous = @($environment | Where-Object { $_ -like "${settingPrefix}PreviousCertificateThumbprints__*=*" } |
        ForEach-Object { $_.Split('=', 2)[1] })

if ($current -and $current -ne $cert.Thumbprint -and $previous -notcontains $current) {
    $previous += $current
}
$previous = @($previous | Where-Object { $_ -ne $cert.Thumbprint })

$setting = Join-Path $PSScriptRoot 'set-service-setting.ps1'
foreach ($line in $environment | Where-Object { $_ -like "${settingPrefix}PreviousCertificateThumbprints__*=*" }) {
    & $setting -Name $line.Split('=', 2)[0] -Remove -ServiceName $ServiceName -RegistryKey $RegistryKey
}
for ($i = 0; $i -lt $previous.Count; $i++) {
    & $setting -Name "${settingPrefix}PreviousCertificateThumbprints__$i" -Value $previous[$i] -ServiceName $ServiceName -RegistryKey $RegistryKey
}
& $setting -Name "${settingPrefix}CertificateThumbprint" -Value $cert.Thumbprint -ServiceName $ServiceName -RegistryKey $RegistryKey
if ($CertStoreLocation -ne 'LocalMachine') {
    & $setting -Name "${settingPrefix}CertificateStoreLocation" -Value $CertStoreLocation -ServiceName $ServiceName -RegistryKey $RegistryKey
}

Write-Host "The service uses certificate $($cert.Thumbprint); earlier certificates kept for decryption: $($previous.Count)."
Write-Host "Restart the service to apply: Restart-Service $ServiceName"
