<#
BrewTray agent setup - deterministic installer / configurator / doctor.
Run from an extracted brewtray repo copy:
  powershell -NoProfile -ExecutionPolicy Bypass -File tools\agent_setup.ps1

Switches:
  -InstallDir <path>  install location (default: C:\Utilities\BrewTray when
                      C:\Utilities exists, else $env:LOCALAPPDATA\BrewTray)
  -ComfyRoot <path>   ComfyUI portable root (default: auto-detect)
  -Port <int>         ComfyUI port (default 8188)
  -DryRun             print the plan, change nothing
  -Doctor             diagnose this machine, change nothing
  -Uninstall          stop BrewTray and remove the install dir

Exit codes: 0 ok, 1 failure. Prints a final "SETUP OK" or
"SETUP FAILED: <reason>" line so an agent can parse the outcome.
All output is ASCII-only (PowerShell 5.1 reads BOM-less files as ANSI).
#>
param(
    [string]$InstallDir = "",
    [string]$ComfyRoot = "",
    [int]$Port = 8188,
    [switch]$DryRun,
    [switch]$Doctor,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$srcRoot = Split-Path -Parent $PSScriptRoot

function Say($m) { Write-Host $m }
function Fail($m) { Say "SETUP FAILED: $m"; exit 1 }

if (-not $InstallDir) {
    if (Test-Path 'C:\Utilities') { $InstallDir = 'C:\Utilities\BrewTray' }
    else { $InstallDir = Join-Path $env:LOCALAPPDATA 'BrewTray' }
}

# ---------- doctor ----------
if ($Doctor) {
    Say "BrewTray doctor"
    Say "OS build: $([System.Environment]::OSVersion.Version.Build)"
    Say "PowerShell: $($PSVersionTable.PSVersion)"
    if (Get-Command git -ErrorAction SilentlyContinue) { Say "git: present" } else { Say "git: missing (zip download still works)" }
    Say "install dir: $InstallDir (exists=$(Test-Path $InstallDir))"
    $sp = Join-Path $InstallDir 'settings.json'
    if (Test-Path $sp) {
        try { Get-Content $sp -Raw | ConvertFrom-Json | Out-Null; Say "settings.json: parses OK" }
        catch { Say "settings.json: PARSE ERROR" }
    } else { Say "settings.json: not present" }
    $t = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'BrewTray\.ps1' -and $_.Name -match 'powershell' }
    if ($t) { Say "tray process: running (pid $($t.ProcessId))" } else { Say "tray process: not running" }
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/system_stats" -UseBasicParsing -TimeoutSec 3
        Say "ComfyUI port ${Port}: responding ($($r.StatusCode))"
    } catch { Say "ComfyUI port ${Port}: NOT responding" }
    Say "DOCTOR DONE"
    exit 0
}

# ---------- uninstall ----------
if ($Uninstall) {
    if ($DryRun) { Say "would stop the tray process and remove $InstallDir"; Say "SETUP OK"; exit 0 }
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'BrewTray\.ps1' -and $_.Name -match 'powershell' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
    Say "uninstalled $InstallDir"
    Say "SETUP OK"
    exit 0
}

# ---------- prereqs ----------
if ($PSVersionTable.PSVersion.Major -lt 5) { Fail "PowerShell 5.1 or newer required" }
if (-not (Test-Path (Join-Path $srcRoot 'BrewTray.ps1'))) { Fail "run from an extracted brewtray repo (tools\agent_setup.ps1 must sit next to BrewTray.ps1)" }

# ---------- ComfyUI detection ----------
if (-not $ComfyRoot) {
    $cands = @('C:\Utilities\ComfyUI\ComfyUI_windows_portable',
               (Join-Path $env:LOCALAPPDATA 'ComfyUI\ComfyUI_windows_portable'),
               'C:\ComfyUI\ComfyUI_windows_portable')
    foreach ($c in $cands) {
        if ((Test-Path (Join-Path $c 'python_embeded\python.exe')) -and (Test-Path (Join-Path $c 'ComfyUI\main.py'))) { $ComfyRoot = $c; break }
    }
}
$comfyUp = $false
try { $null = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/system_stats" -UseBasicParsing -TimeoutSec 3; $comfyUp = $true } catch { }
if (-not $comfyUp) { Say "note: ComfyUI not responding on port $Port yet - BrewTray latches on when it comes up." }
if ($ComfyRoot) { Say "ComfyUI portable root: $ComfyRoot" } else { Say "note: ComfyUI portable root not auto-detected; server.url still works." }

# ---------- plan / dry run ----------
Say "install dir: $InstallDir"
Say "copy: BrewTray.ps1, BrewTray.vbs, BrewTray.bat, icons\, docs\, LICENSE, README.md"
Say "settings: merged into $InstallDir\settings.json (existing keys never clobbered; .bak kept)"
if ($DryRun) { Say "DRY RUN: no changes made"; Say "SETUP OK"; exit 0 }

# ---------- install ----------
if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
foreach ($f in @('BrewTray.ps1', 'BrewTray.vbs', 'BrewTray.bat')) {
    $s = Join-Path $srcRoot $f
    if (-not (Test-Path $s)) { Fail "missing $s in source" }
    Copy-Item $s -Destination $InstallDir -Force
}
foreach ($d in @('icons', 'docs')) {
    $s = Join-Path $srcRoot $d
    if (Test-Path $s) { Copy-Item $s -Destination (Join-Path $InstallDir $d) -Recurse -Force }
}
foreach ($f in @('LICENSE', 'README.md')) {
    $s = Join-Path $srcRoot $f
    if (Test-Path $s) { Copy-Item $s -Destination $InstallDir -Force }
}

# ---------- settings (merge, never clobber) ----------
$settingsPath = Join-Path $InstallDir 'settings.json'
$cfg = $null
if (Test-Path $settingsPath) {
    try { $cfg = Get-Content $settingsPath -Raw | ConvertFrom-Json } catch { $cfg = $null }
    if ($cfg -and -not (Test-Path (Join-Path $InstallDir 'settings.json.bak'))) {
        Copy-Item $settingsPath (Join-Path $InstallDir 'settings.json.bak')
    }
}
if (-not $cfg) {
    $example = Join-Path $srcRoot 'settings.example.json'
    if (-not (Test-Path $example)) { Fail "settings.example.json missing from source" }
    $cfg = Get-Content $example -Raw | ConvertFrom-Json
}
if (-not $cfg.PSObject.Properties['server']) { $cfg | Add-Member -NotePropertyName server -NotePropertyValue ([pscustomobject]@{ }) }
if (-not $cfg.server.PSObject.Properties['url']) { $cfg.server | Add-Member -NotePropertyName url -NotePropertyValue "http://127.0.0.1:$Port" }
if ($ComfyRoot -and -not $cfg.server.PSObject.Properties['comfyRoot']) { $cfg.server | Add-Member -NotePropertyName comfyRoot -NotePropertyValue $ComfyRoot }
if (-not $cfg.PSObject.Properties['notifications']) { $cfg | Add-Member -NotePropertyName notifications -NotePropertyValue ([pscustomobject]@{ completionPopup = $true; popupSeconds = 5 }) }
if (-not $cfg.PSObject.Properties['appearance']) { $cfg | Add-Member -NotePropertyName appearance -NotePropertyValue ([pscustomobject]@{ popupPosition = 'bottom-right'; jobWindowBounds = $null }) }
if (-not $cfg.PSObject.Properties['progress']) { $cfg | Add-Member -NotePropertyName progress -NotePropertyValue ([pscustomobject]@{ jobWindow = $true }) }
$cfg | ConvertTo-Json -Depth 6 | Set-Content -Path $settingsPath -Encoding UTF8
Say "settings: written (merged)"

# ---------- verify ----------
$vbs = Join-Path $InstallDir 'BrewTray.vbs'
if (-not (Test-Path $vbs)) { Fail "BrewTray.vbs missing after install" }
Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$vbs`"" -WindowStyle Hidden
Start-Sleep -Seconds 4
$t = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'BrewTray\.ps1' -and $_.Name -match 'powershell' }
if (-not $t) { Fail "tray process not running after launch" }
Say "tray: running (pid $($t.ProcessId))"
Say "SETUP OK"
Say "next: the tray icon lives in the notification overflow area; run tools\agent_setup.ps1 -Doctor anytime to diagnose."
exit 0