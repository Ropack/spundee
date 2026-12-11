@echo off
rem Invest CLI wrapper (TREK-103, ADR-0020): read-only Trading 212 history
rem import. Call from anywhere, for example:  tool\invest.cmd status
rem The owner sets the API key once, in their own terminal:
rem   tool\invest.cmd key set
rem Builds packages\spundee_invest into a native bundle (exe plus sqlite3.dll)
rem when the sources changed, then runs it. Build messages go to stderr;
rem stdout is always one JSON line.
setlocal
set "INVEST_EXE=%~dp0..\packages\spundee_invest\build\cli\bundle\bin\invest.exe"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0invest-build.ps1" 1>&2
if errorlevel 1 (
  echo {"ok":false,"error":{"code":"build_failed","message":"Building the invest CLI failed; see stderr."}}
  exit /b 1
)
"%INVEST_EXE%" %*
exit /b %ERRORLEVEL%
