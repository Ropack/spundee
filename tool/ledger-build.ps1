<#
.SYNOPSIS
Builds the ledger CLI (packages/spundee_ledger) into a native executable when
it is missing or older than its sources. Used by tool/ledger.cmd.

Uses `dart build cli`, which runs the build hooks of native assets and writes a
bundle with bin\ledger.exe and lib\sqlite3.dll (the entry record store,
ADR-0011). `dart compile exe` cannot load SQLite at run time
(packages/spundee_records/README.md).
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$pkg = Join-Path $repo 'packages/spundee_ledger'
$records = Join-Path $repo 'packages/spundee_records'
$out = Join-Path $pkg 'build/cli'
$exe = Join-Path $out 'bundle/bin/ledger.exe'
$sqlite = Join-Path $out 'bundle/lib/sqlite3.dll'

$sources = @(Get-ChildItem -Recurse -File -Filter *.dart (Join-Path $pkg 'bin'), (Join-Path $pkg 'lib'), (Join-Path $records 'lib'))
$sources += Get-Item (Join-Path $pkg 'pubspec.yaml'), (Join-Path $records 'pubspec.yaml'), (Join-Path $repo 'pubspec.lock')
$newest = ($sources | Measure-Object -Property LastWriteTimeUtc -Maximum).Maximum

# Skip only when the whole bundle is there: without lib\sqlite3.dll every
# record command fails with store_open_failed.
if ((Test-Path $exe) -and (Test-Path $sqlite) -and
    (Get-Item $exe).LastWriteTimeUtc -ge $newest) { exit 0 }

Write-Output 'Building the ledger CLI...'
Push-Location $pkg
try {
    # Always resolve before compiling: an existing package config can be stale
    # (for example one older than the pub workspace). Builds are rare, so this
    # is cheaper than guessing from file times whether it is still valid.
    & dart pub get
    if ($LASTEXITCODE -ne 0) { exit 1 }
    & dart build cli -t bin/ledger.dart -o $out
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
