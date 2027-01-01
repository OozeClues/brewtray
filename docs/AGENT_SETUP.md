# Agent Setup Guide: BrewTray + headless ComfyUI

**Audience:** the AI assistant (or human) performing the setup — e.g., an agent handling a user who followed [LowAngleMuse's Anima OneClick blueprint](https://github.com/LowAngleMuse/anima-oneclick-blueprint) or any similar script-based ComfyUI install.

**Goal:** make the existing ComfyUI start/stop scripts run the server **headless** (no console window, no browser tab) and **piggyback BrewTray** — the tray tool opens when the server starts and closes when it stops.

**Time:** ~10 minutes. **Risk:** low — all changes are additive and reversible (Step 5).

---

## Ground rules (from the blueprint, still apply)

1. **Inspect before modifying.** Read the user's existing start/stop scripts first; adapt the snippets below to their actual paths and structure rather than blind-replacing.
2. **Respect user control.** Ask before overwriting their scripts; keep a backup copy of each file you change (`*.bak`).
3. **Never hardcode API keys** anywhere.
4. **Architecture:** BrewTray itself is architecture-neutral (PowerShell). If this is a Windows-on-ARM machine, keep preferring native ARM64 builds for everything else (the blueprint's ARM64 portable, ARM64 Python/torch, etc.) — BrewTray does not change that calculus.
5. **Adapt paths.** Wherever you see `<AI_ROOT>`, substitute the user's actual install root (the blueprint calls it that; e.g. `D:\AI` or `C:\Utilities`).

## Step 1 — Install BrewTray

1. Copy the BrewTray folder to a stable location — recommended `<AI_ROOT>\BrewTray` (or `C:\Utilities\BrewTray` if that's the user's tools root). Do **not** put it inside the ComfyUI portable folder (updates could overwrite it).
2. Create `settings.json` next to `BrewTray.ps1` from `settings.example.json`, setting:
   - `server.url` → the user's ComfyUI address (default `http://127.0.0.1:8188`; change the port only if their setup uses one)
   - `server.pythonPath` → the Python interpreter their ComfyUI portable uses (e.g. `<AI_ROOT>\ComfyUI\ComfyUI_windows_portable\python_embeded\python.exe`)
   - `server.startScript` → the path to their start script (only if you keep a Python start script — see Step 2 Option A)
3. Verify it starts: run `BrewTray.vbs`, confirm the tray icon appears (warm = server reachable, gray = not yet). Exit it again via the menu.

> Note: BrewTray's own **Start** action is configurable independently of these scripts
> (`server.comfyRoot` / `server.startCommand` in `settings.json`, or the tray's
> **Configure server…** dialog). The scripts remain the recommended lifecycle owners
> when you want headless start + tray piggyback, but BrewTray functions without them.

## Step 2 — Make the start script headless + launch the tray

Pick whichever matches the user's setup.

### Option A — Python start script (blueprint's `start_anima.py` style)

Replace the body of the start script with a headless launcher. Key changes vs. a visible launcher: **no `webbrowser.open`, no new console** (`CREATE_NO_WINDOW`), **output redirected to a log file**, and **tray launch after readiness**.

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
            print(f"ERROR: not up in 180s — check {LOG}")
            sys.exit(1)
    # Piggyback: open the tray tool (single-instance guard makes repeats harmless)
    if TRAY_VBS.exists():
        subprocess.Popen(["wscript.exe", str(TRAY_VBS)],
                         creationflags=CREATE_NO_WINDOW)
        print("BrewTray launched.")
    else:
        print(f"NOTE: {TRAY_VBS} not found — tray not launched.")

if __name__ == "__main__":
    main()
```

Notes:
- The log file replaces the console — tell the user where it is (`comfyui.log`) for diagnostics; it grows over time and can be deleted/rotated freely.
- If their script previously opened a browser, **remove that** — the whole point is no distraction. The tray's menu item *Open ComfyUI UI* covers on-demand browsing.

### Option B — plain `.bat` launcher (no Python script)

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

(`start "" /b ... >> log 2>&1` keeps the server attached to no window; the readiness poll avoids launching the tray against a dead server.)

## Step 3 — Make the stop script close the tray

Whatever their stop mechanism is (Python script, `.bat`, or manual), it must, **after** killing the server, also terminate BrewTray. The robust selector is the command line:

```powershell
Get-CimInstance Win32_Process |
  Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'BrewTray' -and $_.Name -match 'powershell|wscript' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```

- In a Python stop script: run the above via `subprocess.run(["powershell", "-NoProfile", "-Command", "<snippet>"])` after the server kill (or reuse their existing netstat/taskkill listener-kill for the server, then the snippet for the tray).
- In a `.bat`: `powershell -NoProfile -Command "<snippet>"` as the last line.
- Order matters: server first, then tray (the tray's own *Stop ComfyUI server* menu does both in the right order if the user prefers one click).

## Step 4 — Verify end-to-end

1. Run the (new) start script → ComfyUI answers on the port (`/system_stats` 200), **no browser tab opens**, **no console window** remains, tray icon is **warm**.
2. Trigger a test generation (their batch tool or any workflow) → on completion: balloon + popup with the thumbnail appear.
3. Tray menu: *Flush model cache*, *Clear queue*, *Interrupt* each return a confirmation balloon and behave correctly.
4. Run the (new) stop script → server port closed **and** tray icon gone.
5. Restart once more → tray latches onto the running server automatically (warm icon, correct queue tooltip).
6. Confirm `settings.json` survived (toggles changed via the menu persist across restarts).

## Step 5 — Rollback (if needed)

- Restore the `*.bak` copies of the start/stop scripts.
- Kill BrewTray: the Step 3 snippet, or `Stop-Process` on the `powershell` process running `BrewTray.ps1`.
- Delete the BrewTray folder if the user no longer wants it. Nothing else on the system depended on it.

---

*BrewTray is MIT-licensed and dependency-free; it only ever talks to the local ComfyUI server. See `docs/USAGE.md` in the BrewTray folder for the full feature/settings reference.*