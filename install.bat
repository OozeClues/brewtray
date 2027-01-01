@echo off
rem Install/copy BrewTray to its runtime location.
rem Preserves any existing settings.json in the target (never overwrites user settings).
robocopy "%~dp0" "C:\Utilities\BrewTray" /E /XD .git /XF settings.json >nul
if errorlevel 8 (
    echo INSTALL FAILED - see robocopy output above.
    exit /b 1
)
echo BrewTray installed to C:\Utilities\BrewTray
echo Start it with: C:\Utilities\BrewTray\BrewTray.vbs