@echo off
rem Runs the BrewTray tests. Safe while BrewTray and ComfyUI are open.
powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Run-Tests.ps1"
set "RESULT=%ERRORLEVEL%"
if not "%~1"=="--no-pause" pause
exit /b %RESULT%
