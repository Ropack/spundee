#Requires -Version 5.1
<#
.SYNOPSIS
    Sets a least-privilege ACL on the Spundee server data folder.

.DESCRIPTION
    The data folder holds the database (with its -wal file) and the attachments. By default a
    folder under C:\ProgramData inherits read and create rights for BUILTIN\Users and full
    control for CREATOR OWNER, so any local user could read the data or plant files in it.

    This script breaks inheritance, drops every inherited entry and leaves exactly:
    - SYSTEM: full control
    - Administrators: full control
    - the given account (the service account): modify
    All three apply to the folder, its subfolders and files. Existing children get the new
    inherited entries. Well-known SIDs are used, so it works on non-English Windows.

    Safe to run again: the result is the same ACL every time.

.EXAMPLE
    .\server\deploy\set-data-acl.ps1 -DataDir "$env:ProgramData\spundee\server" -Account 'NT SERVICE\SpundeeServer'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DataDir,
    [Parameter(Mandatory)][string]$Account
)

$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

# S-1-5-18 = LocalSystem, S-1-5-32-544 = BUILTIN\Administrators.
& icacls.exe $DataDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "${Account}:(OI)(CI)M" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed with exit code $LASTEXITCODE." }
