@echo off
rem Ledger CLI wrapper (TREK-69). Call from anywhere, for example from the
rem entry\ workspace:  ..\tool\ledger.cmd wallets
rem Builds packages\spundee_ledger into a native bundle (exe plus sqlite3.dll)
rem when the sources changed, then runs it. Build messages go to stderr;
rem stdout is always one JSON line.
setlocal
set "LEDGER_EXE=%~dp0..\packages\spundee_ledger\build\cli\bundle\bin\ledger.exe"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ledger-build.ps1" 1>&2
if errorlevel 1 (
  echo {"ok":false,"error":{"code":"build_failed","message":"Building the ledger CLI failed; see stderr."}}
  exit /b 1
)
"%LEDGER_EXE%" %*
exit /b %ERRORLEVEL%
