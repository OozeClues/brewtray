' BrewTray hidden launcher — runs the tray tool with no console flash.
' Double-click this to start/keep BrewTray running in the system tray.
Option Explicit
Dim sh, scriptDir
Set sh = CreateObject("WScript.Shell")
scriptDir = Left(WScript.ScriptFullName, InStrRev(WScript.ScriptFullName, "\"))
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & scriptDir & "BrewTray.ps1""", 0, False
Set sh = Nothing