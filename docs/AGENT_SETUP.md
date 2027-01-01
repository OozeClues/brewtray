# Agent Setup Guide: BrewTray

**Audience:** the AI assistant (or human) performing the setup — e.g. an agent handling a user of [LowAngleMuse's Anima OneClick blueprint](https://github.com/LowAngleMuse/anima-oneclick-blueprint) or any similar ComfyUI install.

**Goal:** install **BrewTray** — a zero-dependency Windows system-tray companion for ComfyUI (live job queue, completion card with the finished image, cache controls, themed tray states) — on the user's machine, and optionally wire the user's existing start/stop scripts to run ComfyUI headless with BrewTray piggyback.

**Time:** ~5 minutes. **Risk:** low — everything lands in one folder, nothing is registered system-wide, and uninstall is one switch.

---

## One-prompt install (paste this into your agent)

> Read https://raw.githubusercontent.com/OozeClues/brewtray/main/docs/AGENT_SETUP.md and set up BrewTray on my machine following that document. My ComfyUI is from LowAngleMuse's blueprint.

The agent then follows the steps below. No agent? Download the latest release zip and run `install.bat` (or double-click `BrewTray.vbs` afterwards).

---

## Step 1 — Get the code

BrewTray needs no git, but git is cleaner if present:

```powershell
# preferred, if git exists:
git clone https://github.com/OozeClues/brewtray.git "$env:TEMP\brewtray-setup"

# otherwise (no git required):
Invoke-WebRequest -UseBasicParsing `
  -Uri "https://codeload.github.com/OozeClues/brewtray/zip/refs/heads/main" `
  -OutFile "$env:TEMP\brewtray.zip"
Expand-Archive "$env:TEMP\brewtray.zip" "$env:TEMP\brewtray-setup" -Force
# (the zip extracts to a brewtray-main subfolder - use that as the repo root)
```

## Step 2 — Run the setup script

From the repo root you just fetched:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\agent_setup.ps1
```

The script is deterministic and idempotent; it prints a plan, installs, configures, launches and verifies, and ends with a parseable **`SETUP OK`** or **`SETUP FAILED: <reason>`** line. Relay that line to the user.

| Switch | Effect |
|---|---|
| `-InstallDir <path>` | install location (default: `C:\Utilities\BrewTray` when `C:\Utilities` exists, else `%LOCALAPPDATA%\BrewTray`; no admin needed either way) |
| `-ComfyRoot <path>` | ComfyUI portable root (auto-detected from common layouts otherwise) |
| `-Port <int>` | ComfyUI port (default 8188) |
| `-DryRun` | print the plan, change nothing |
| `-Doctor` | diagnose the machine (OS, PowerShell, git, install dir, settings parse, tray process, port), change nothing |
| `-Uninstall` | stop BrewTray and remove the install dir |

What it does, in order: prereq check → detect ComfyUI (port probe + common portable roots) → copy program files, `icons\`, `docs\`, LICENSE, README → **merge** `settings.json` (existing keys are never clobbered; a `settings.json.bak` is kept on first write) → launch the tray hidden → verify the tray process is alive → print `SETUP OK`.

If ComfyUI is not running yet the script says so and continues — BrewTray shows the offline tray state and latches on when the server comes up.

## Step 3 — Verify

1. Tray icon appears in the **notification overflow area** (not necessarily the visible taskbar strip): warm = server reachable, gray = not yet.
2. Trigger a test generation → on completion a **card popup** shows the finished image with View / Folder buttons and a click-elsewhere-to-dismiss hint (auto-hides per the popup-duration setting).
3. Optional: `tools\agent_setup.ps1 -Doctor` for a one-screen health report; `brewtray.log` beside the install for details.

---

## Optional — headless ComfyUI + tray piggyback (blueprint integration)

If the user's start/stop scripts currently open a console window and a browser tab, make them headless and have them open/close the tray.

### Ground rules

1. **Inspect before modifying.** Read the user's existing start/stop scripts first; adapt snippets to their actual paths and structure rather than blind-replacing.
2. **Respect user control.** Ask before overwriting their scripts; keep a backup copy of each file you change (`*.bak`).
3. **Never hardcode API keys** anywhere.
4. **Architecture:** BrewTray itself is architecture-neutral (PowerShell). On Windows-on-ARM, keep preferring native ARM64 builds for everything else — BrewTray does not change that calculus.
5. **Adapt paths.** Wherever you see `<AI_ROOT>`, substitute the user's actual install root (the blueprint calls it that; e.g. `D:\AI` or `C:\Utilities`).

### Option A — Python start script (blueprint's `start_anima.py` style)

Key changes vs. a visible launcher: **no `webbrowser.open`, no new console** (`CREATE_NO_WINDOW`), **output redirected to a log file**, and **tray launch after readiness**.

```python
r"""Headless ComfyUI starter + BrewTray piggyback.
Adjust COMFY_ROOT / PORT / TRAY_VBS to the user's install."""
import pathlib, socket, subprocess, sys, time, urllib.request

COMFY_ROOT = pathlib.Path(r"<AI_ROOT>\ComfyUI\ComfyUI_windows_portable")
PY   = COMFY_ROOT / "python_embeded" / "python.exe"
MAIN = COMFY_ROOT / "ComfyUI" / "main.py"
LOG  = pathlib.Path(r"<AI_ROOT>\anima_tools\logs\comfyui.log")   # any stable path
PORT = 8188
TRAY_VBS = pathlib.Path(r"<AI_ROOT>\BrewTray\BrewTray.vbs")
CREATE_NO_WINDOW = 0x08000000

def port_open(port):
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.5)
        return s.connect_ex(("127.0.0.1", port)) == 0

def main():
    if port_open(PORT):
        print(f"ComfyUI already running on {PORT}.")
    else:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        log = open(LOG, "a", buffering=1, encoding="utf-8", errors="replace")
        log.write(f"\n=== start {time.strftime('%Y-%m-%d %H:%M:%S')} ===\n")
        subprocess.Popen(
            [str(PY), str(MAIN), "--windows-standalone-build", "--port", str(PORT)],
            cwd=str(COMFY_ROOT / "ComfyUI"),
            creationflags=CREATE_NO_WINDOW, stdout=log, stderr=log,
        )
        print("Waiting for ComfyUI...")
        for _ in range(180):
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{PORT}/system_stats", timeout=2) as r:
                    if r.status == 200:
                        print("ComfyUI is up (headless).")
                        break
            except Exception:
                time.sleep(1)
        else:
            print(f"ERROR: not up in 180s - check {LOG}")
            sys.exit(1)
    # Piggyback: open the tray tool (single-instance guard makes repeats harmless)
    if TRAY_VBS.exists():
        subprocess.Popen(["wscript.exe", str(TRAY_VBS)],
                         creationflags=CREATE_NO_WINDOW)
        print("BrewTray launched.")
    else:
        print(f"NOTE: {TRAY_VBS} not found - tray not launched.")

if __name__ == "__main__":
    main()
```

Notes:
- The log file replaces the console — tell the user where it is (`comfyui.log`); it grows over time and can be deleted/rotated freely.
- If their script previously opened a browser, **remove that** — the tray's *Open ComfyUI UI* menu item covers on-demand browsing.

### Option B — plain `.bat` launcher

```bat
@echo off
rem Headless ComfyUI + BrewTray (adjust paths)
set "ROOT=<AI_ROOT>\ComfyUI\ComfyUI_windows_portable"
set "LOG=<AI_ROOT>\anima_tools\logs\comfyui.log"
if not exist "%LOG%" mkdir "<AI_ROOT>\anima_tools\logs"
start "" /b "%ROOT%\python_embeded\python.exe" "%ROOT%\ComfyUI\main.py" --windows-standalone-build --port 8188 >> "%LOG%" 2>&1
rem wait for readiness (up to 180s)
powershell -NoProfile -Command "for($i=0;$i -lt 180;$i++){try{(Invoke-WebRequest http://127.0.0.1:8188/system_stats -UseBasicParsing -TimeoutSec 2)|Out-Null;exit 0}catch{Start-Sleep 1}};exit 1"
if errorlevel 1 (echo ComfyUI failed to start - see %LOG% & pause & exit /b 1)
start "" wscript.exe "<AI_ROOT>\BrewTray\BrewTray.vbs"
echo ComfyUI headless + BrewTray running.
```

### Making the stop script close the tray

Whatever their stop mechanism is, after killing the server it must also terminate BrewTray. The robust selector is the command line:

```powershell
Get-CimInstance Win32_Process |
  Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'BrewTray' -and $_.Name -match 'powershell|wscript' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```

Order matters: server first, then tray. (BrewTray's own *Stop ComfyUI server* menu does both in the right order if the user prefers one click.)

### Rollback (if needed)

- Restore the `*.bak` copies of any start/stop scripts you changed.
- `tools\agent_setup.ps1 -Uninstall` removes the install dir and stops the tray. Nothing else on the system depended on it.

---

*BrewTray is MIT-licensed and dependency-free; it only ever talks to the local ComfyUI server. See `docs/USAGE.md` in the BrewTray folder for the full feature/settings reference.*