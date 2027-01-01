# BrewTray

**A system-tray companion for [ComfyUI](https://github.com/comfyanonymous/ComfyUI)** — watch your generation queue from the tray, get a popup with the finished image, and control the server (flush cache, clear queue, interrupt, stop) without opening a browser.

A single PowerShell script with **zero dependencies** (Windows PowerShell 5.1 + built-in .NET WinForms). Native ARM64/x64. Works with any ComfyUI server — it latches onto a running default-port instance automatically, and you can point it at a custom port.

The name is a double brew: steeping tea and brewing generations. ☕

## Quick start

1. Copy this folder anywhere (or run `install.bat` → `C:\Utilities\BrewTray`).
2. Double-click **`BrewTray.vbs`** (hidden launch, no console flash).
3. Done — the tray icon appears; if ComfyUI is running it latches on immediately.

## Server configuration

BrewTray is standalone — it never requires a particular ComfyUI install layout or
setup scripts. **Stop** is always port-based (kills whatever listens on the connected
port). **Start** resolves in this order:

1. `server.startCommand` — a full command override (placeholders `{port}`, `{root}`, `{python}`)
2. `server.comfyRoot` — a ComfyUI *portable* root; BrewTray derives
   `<root>\python_embeded\python.exe <root>\ComfyUI\main.py --windows-standalone-build --port N`
   and logs to `comfyui-server.log` beside settings
3. legacy `server.pythonPath` + `server.startScript` (invoked with `--quiet`)

Configure any of these from the tray menu (**Configure server…**) or by editing
`settings.json`. If external scripts or another app own the server lifecycle (e.g.
headless start/stop scripts that also open/close the tray), BrewTray simply latches
onto whatever is running — such scripts are optional integration, not a dependency.

## Features

- Tray icon with live online/offline state + queue tooltip
- Completion popups with the finished image thumbnail
- Balloon notifications (completions, errors, actions) — every one toggleable
- Menu: Open UI · Start server · Stop server · Flush cache · Clear queue · Interrupt · Change port
- Persistent `settings.json` (toggles + port), live-editable from the menu
- Piggyback integration: ComfyUI start/stop scripts can open/close it automatically

## Docs

- **[docs/USAGE.md](docs/USAGE.md)** — full manual: menu reference, settings, port behavior, integration, troubleshooting, FAQ
- **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)** — for setup agents: wire BrewTray into a LowAngleMuse-blueprint (or any ComfyUI portable) setup so start/stop scripts run ComfyUI headless and manage the tray

## Roadmap

- **v0.2** — floating job-queue window + live per-step progress (ComfyUI WebSocket)
- **v0.3** — denoising preview frames during sampling (resolving-preview style)
- **v0.4** — themed tray icons: boiler/kettle or teacup with a status light (amber = offline, green = connected, steam/splash = job active); artwork may be generated through the Anima pipeline itself

## License

MIT — see [LICENSE](LICENSE). © 2026 OozeClues