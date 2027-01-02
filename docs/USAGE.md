# BrewTray Usage Guide

Full manual for the BrewTray system-tray companion for ComfyUI. For a quick overview see the [README](../README.md); for wiring BrewTray into an automated ComfyUI setup, see [AGENT_SETUP.md](AGENT_SETUP.md).

## Running BrewTray

- **Normal use:** double-click `BrewTray.vbs` — starts hidden (no console window).
- **Debugging:** double-click `BrewTray.bat` — starts with a visible console.
- **Single instance:** launching again while BrewTray is running does nothing.
- **Exit:** tray menu → `Exit` (or `Stop ComfyUI server`, which stops the server *and* quits BrewTray).

BrewTray needs nothing installed: Windows PowerShell 5.1 and the .NET Framework that ships with Windows are enough. It runs natively on ARM64 and x64.

## The tray icon

| State | Icon | Tooltip |
|---|---|---|
| Connected | warm brown circle with ascending amber dots | `N running, M pending · port X` |
| Offline | gray circle | `ComfyUI offline` |

Double-click the icon to open the ComfyUI web UI in your browser.

## Menu reference

| Item | Action |
|---|---|
| **Open ComfyUI UI** | Opens the web UI in your default browser |
| **Start ComfyUI server** | Runs your configured start action (see Server connection below); needs a start configuration |
| **Configure server…** | Opens the server-config dialog: port, ComfyUI portable root, start-command override |
| **Stop ComfyUI server** | Kills the server process listening on the connected port, then quits BrewTray |
| **Flush model cache** | `POST /free {"unload_models": true, "free_memory": true}` — unloads cached models from VRAM/RAM without stopping the server |
| **Clear queue** | `POST /queue {"clear": true}` — drops pending jobs (the running job is unaffected) |
| **Interrupt current job** | `POST /interrupt` — stops the running job |
| **Job window** | Shows/hides the floating job-queue window (visibility and position persist) |
| **Change server port…** | Asks for a port number, saves it to settings, and reconnects |
| **Notifications** | Toggles: completion card popup, popup duration (1/5/15 s or stay) — saved instantly |
| **Open settings folder** | Opens the folder containing `settings.json` |
| **About** | Version + license info |
| **Exit** | Quits BrewTray (server keeps running) |

## Completion card

When a queued job finishes successfully, BrewTray:

1. Fetches the job's output images from `/history`,
2. Shows a **floating card** with the first image's thumbnail, its name, and folder, if `completionPopup` is on. The card auto-hides after `popupSeconds` (menu: 1 / 5 / 15 s, or stay until dismissed) and dismisses on click; **View** / **Folder** buttons open the image and its output directory.

If a job **errors**, it appears as a red row in the job window and in the log (no popup). Cancelled/interrupted jobs stay silent. Balloon notifications were removed entirely (they overlapped the card); OS toast notifications are deferred to the packaged v1.0 build — current Windows silently drops toasts from unpackaged apps without a registered identity.

Popups only fire for jobs BrewTray saw enter the queue (or jobs already running when it connected) — it won't replay your entire history on startup.

## Server connection & ports

- On startup BrewTray probes `server.url` (default `http://127.0.0.1:8188`).
- **Auto-latch:** if the configured URL isn't responding but a ComfyUI *is* responding on the default port 8188, BrewTray latches onto 8188 and notes it in the tray tooltip. The same re-latch happens automatically if the connection drops mid-session.
- **Custom port:** set `server.url` in `settings.json`, or use the tray's **Change server port…** item (saved to settings immediately).
- **Start vs stop universality:** stop always kills the port listener, so it works no matter who started the server. Start resolves `startCommand` > `comfyRoot` (portable) > legacy `pythonPath`+`startScript`; with none configured the menu explains what to set. BrewTray never requires external setup scripts — lifecycle scripts that open/close the tray are optional integration.
- Anything ComfyUI-compatible works — BrewTray only uses standard endpoints (`/queue`, `/history`, `/view`, `/free`, `/interrupt`) and doesn't care which models or workflows the server runs.

## Job window & job visibility (v0.2)

The floating job-queue window lists three kinds of rows:

- **pending** — ids currently in ComfyUI's queue (`/queue`).
- **running** — *inferred*: an id that was seen pending and then left the queue before
  landing in `/history` (i.e. a job that started after being queued behind another job).
  ComfyUI v0.50 does not list running jobs in `/queue` at all, and it does not broadcast
  execution events to clients that didn't submit the job (`execution_start` is sent with
  `broadcast=False`, routed only to the submitting client's websocket). A job submitted to
  an idle server is therefore invisible until it completes; per-step progress for external
  jobs is unavailable either way.
- **completed** — the last 30 finished jobs with status (success / error / cancelled),
  the **seed and a prompt snippet** used (full text available via right-click), and finish
  time. Double-click a completed row to open its output image. Right-click a row for a
  context menu: copy prompt, negative prompt, seed, sampler settings, all job meta,
  job id, or the image URL to the clipboard.

The tray tooltip summarizes counts (`N pending, M running`). The completion card
fires from `/history` detection. If ComfyUI adds monitor-mode event broadcasting
upstream, live per-step progress becomes a small websocket addition (roadmap v0.3).

The window also shows a **memory line** (VRAM / RAM *in use* vs total, refreshed from
`/system_stats`) with a **Clear cache** button beside it — the same `POST /free` action as
the tray menu, for clearing model cache in context while watching memory pressure.

The job window is close-only by design: it has no minimize/maximize boxes and no taskbar
entry, so `X` hides it and the tray's **Job window** item is the way to bring it back
(what you hide is also what the setting remembers).

## Settings (`settings.json`)

Stored next to `BrewTray.ps1` (created on first run from defaults). Every key is optional.

```json
{
  "server": {
    "url": "http://127.0.0.1:8188",
    "pythonPath": "C:\\Utilities\\ComfyUI\\ComfyUI_windows_portable\\python_embeded\\python.exe",
    "startScript": "C:\\Utilities\\anima_tools\\start_anima.py"
  },
  "notifications": {
    "completionPopup": true,
    "popupSeconds": 5
  },
  "appearance": {
    "popupPosition": "bottom-right"
  },
  "progress": {
    "jobWindow": false
  }
}
```

| Key | Default | Meaning |
|---|---|---|
| `server.url` | `http://127.0.0.1:8188` | ComfyUI server address (host + port) |
| `server.comfyRoot` | — | ComfyUI *portable* root; used to derive the start command |
| `server.startCommand` | — | Full start-command override (`{port}`/`{root}`/`{python}` placeholders) |
| `server.pythonPath` | — | Legacy: interpreter for the legacy start path |
| `server.startScript` | — | Legacy: start script invoked with `--quiet` |
| `notifications.completionPopup` | `true` | Floating completion card with the finished image |
| `notifications.popupSeconds` | `5` | Popup auto-hide delay in seconds; menu offers 1 / 5 / 15 s or **Stay until dismissed** (`0` = no auto-hide; click the popup to close it) |
| `appearance.popupPosition` | `bottom-right` | `bottom-right` / `bottom-left` / `top-right` / `top-left` |
| `appearance.jobWindowBounds` | — | Remembered job-window position/size |
| `progress.jobWindow` | `true` | Show the floating job-queue window at startup |

Menu toggles write the same file — edits from either side persist.

## Integration with ComfyUI lifecycle scripts

BrewTray is built to piggyback on a ComfyUI start/stop pair:

- **Start script** → after the server is ready, launch the tray:
  `wscript.exe "<install>\BrewTray.vbs"` (fire-and-forget; the single-instance guard makes repeats harmless).
- **Stop script** → after killing the server, close the tray by finding processes whose command line contains `BrewTray.ps1`:
  ```powershell
  Get-CimInstance Win32_Process |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'BrewTray' -and $_.Name -match 'powershell|wscript' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  ```
- From the tray itself, **Stop ComfyUI server** performs the full shutdown (server + tray) in one click.

A copy-pasteable guide for wiring this into an automated setup (including LowAngleMuse's blueprint) is in [AGENT_SETUP.md](AGENT_SETUP.md).

## Troubleshooting

- **Gray icon / "ComfyUI offline"** — nothing is answering at the configured URL. Start the server (menu → *Start ComfyUI server*), or check the port (*Change server port…*). BrewTray also auto-latches to a live 8188 instance.
- **No popup on completion** — check `notifications.completionPopup`; confirm the job produced an `output`-type image (workflows that only save intermediate data won't trigger it); check the ComfyUI console/log for job errors (an errored job shows a warning balloon instead, if enabled).
- **Script blocked by policy** — use the `.vbs`/`.bat` launchers; they pass `-ExecutionPolicy Bypass`. Running `powershell -File BrewTray.ps1` directly self-relaunches in STA mode but may still be blocked by a restrictive policy.
- **Two servers on different ports** — point BrewTray at the one you want via settings or the port menu; it shows the active port in the tooltip.

## FAQ

**Why PowerShell and not Python?** Zero dependencies: PowerShell 5.1 + WinForms ship with Windows, so BrewTray runs anywhere ComfyUI runs without installing anything. (The typical ComfyUI portable Python lacks tkinter, which rules out the usual Python tray route.)

**Does it work with any ComfyUI?** Yes — it uses only standard API endpoints and is model/workflow-agnostic. It's been developed against the Anima pipeline but connects to any server.

**Is anything sent off-machine?** No. BrewTray talks only to your local ComfyUI server (`127.0.0.1` by default). No telemetry, no cloud services.

**ARM64 Windows?** Yes — tested natively on Windows-on-ARM (RTX Spark). PowerShell and WinForms are architecture-neutral here.

**Does closing the terminal/Hermes/agent kill BrewTray or ComfyUI?** BrewTray runs as its own hidden process, independent of anything that launched it. A headless ComfyUI started by a script survives its launcher too; use the stop script (or the tray's *Stop ComfyUI server*) to shut things down deliberately.

## Roadmap

- **v0.2** — floating job-queue window (pending/running/done rows, thumbnails) + live per-step progress (`x/y`) via the ComfyUI WebSocket.
- **v0.3** — denoising preview frames during sampling (resolving-preview style, via ComfyUI's `--preview-method`).

## For developers

- Repo layout: `BrewTray.ps1` (the whole tool), `BrewTray.vbs`/`.bat` (launchers), `install.bat` (copy to `C:\Utilities\BrewTray`, preserves `settings.json`), `settings.example.json`.
- Development happens in the git repo; the runtime copy lives in the install folder. After changing the repo, re-run `install.bat`.
- Automated tests: double-click `tests\run-tests.bat` (about 20 s). They run the real script against a fake ComfyUI, so your server, settings and clipboard are untouched. For scripts, `tests\run-tests.bat --no-pause` exits 0 on success and 1 on failure.
- Test loop: `BrewTray.bat` (visible console for errors) → trigger a generation → watch popup/balloon → check `settings.json` persistence.