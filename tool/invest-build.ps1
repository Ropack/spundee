<#
.SYNOPSIS
Builds the invest CLI (packages/spundee_invest) into a native executable when
it is missing or older than its sources. Used by tool/invest.cmd.

Uses `dart build cli`, which runs the build hooks of native assets and writes a
bundle with bin\invest.exe and lib\sqlite3.dll (the Trading 212 store,
ADR-0020). `dart compile exe` cannot load SQLite at run time
(packages/spundee_records/README.md).
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$pkg = Join-Path $repo 'packages/spundee_invest'
$out = Join-Path $pkg 'build/cli'
$exe = Join-Path $out 'bundle/bin/invest.exe'
$sqlite = Join-Path $out 'bundle/lib/sqlite3.dll'

$sources = @(Get-ChildItem -Recurse -File -Filter *.dart (Join-Path $pkg 'bin'), (Join-Path $pkg 'lib'))
$sources += Get-Item (Join-Path $pkg 'pubspec.yaml'), (Join-Path $repo 'pubspec.lock')
$newest = ($sources | Measure-Object -Property LastWriteTimeUtc -Maximum).Maximum

# Skip only when the whole bundle is there: without lib\sqlite3.dll every
# store command fails with store_open_failed.
if ((Test-Path $exe) -and (Test-Path $sqlite) -and
    (Get-Item $exe).LastWriteTimeUtc -ge $newest) { exit 0 }

Write-Output 'Building the invest CLI...'
Push-Location $pkg
try {
    # Always resolve before compiling: an existing package config can be stale
    # (for example one older than the pub workspace). Builds are rare, so this
    # is cheaper than guessing from file times whether it is still valid.
    & dart pub get
    if ($LASTEXITCODE -ne 0) { exit 1 }
    & dart build cli -t bin/invest.dart -o $out
    if ($LASTEXITCODE -ne 0) { exit 1 }
    if (-not (Test-Path $sqlite)) {
        [Console]::Error.WriteLine("The build did not write $sqlite.")
        exit 1
    }
    # The build may keep the old exe's time when nothing changed; touch it so
    # the staleness check above does not rebuild on every call.
    (Get-Item $exe).LastWriteTimeUtc = [DateTime]::UtcNow
}
finally {
    Pop-Location
}
