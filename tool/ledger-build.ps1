<#
.SYNOPSIS
Builds the ledger CLI (packages/spundee_ledger) into a native executable when
it is missing or older than its sources. Used by tool/ledger.cmd.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$pkg = Join-Path $repo 'packages/spundee_ledger'
$exe = Join-Path $pkg 'build/ledger.exe'

$sources = @(Get-ChildItem -Recurse -File -Filter *.dart (Join-Path $pkg 'bin'), (Join-Path $pkg 'lib'))
$sources += Get-Item (Join-Path $pkg 'pubspec.yaml'), (Join-Path $repo 'pubspec.lock')
$newest = ($sources | Measure-Object -Property LastWriteTimeUtc -Maximum).Maximum

if ((Test-Path $exe) -and (Get-Item $exe).LastWriteTimeUtc -ge $newest) { exit 0 }

Write-Output 'Building the ledger CLI...'
Push-Location $pkg
try {
    # Always resolve before compiling: an existing package config can be stale
    # (for example one older than the pub workspace). Builds are rare, so this
    # is cheaper than guessing from file times whether it is still valid.
    & dart pub get
    if ($LASTEXITCODE -ne 0) { exit 1 }
    New-Item -ItemType Directory -Force -Path (Split-Path $exe) | Out-Null
    & dart compile exe bin/ledger.dart -o $exe
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
finally {
    Pop-Location
}
