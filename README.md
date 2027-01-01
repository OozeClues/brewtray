# BrewTray

**A system-tray companion for [ComfyUI](https://github.com/comfyanonymous/ComfyUI)** — watch your generation queue from the tray, get a popup with the finished image, and control the server (flush cache, clear queue, interrupt, stop) without opening a browser.

A single PowerShell script with **zero dependencies** (Windows PowerShell 5.1 + built-in .NET WinForms). Native ARM64/x64. Works with any ComfyUI server — it latches onto a running default-port instance automatically, and you can point it at a custom port.

The name is a double brew: steeping tea and brewing generations. ☕

## Quick start

1. Copy this folder anywhere (or run `install.bat` → `C:\Utilities\BrewTray`).
2. Double-click **`BrewTray.vbs`** (hidden launch, no console flash).
3. Done — the tray icon appears; if ComfyUI is running it latches on immediately.

## One-prompt install

Paste this into your AI agent:

> Read https://raw.githubusercontent.com/OozeClues/brewtray/main/docs/AGENT_SETUP.md and set up BrewTray on my machine following that document.

(No agent? Download the latest release zip and run `install.bat`.)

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
- Completion **card popup** with the finished image, View / Folder buttons, click-elsewhere-to-dismiss, and auto-hide (1/5/15 s or stay-until-dismissed). OS toast notifications are deferred to the packaged v1.0 build (current Windows drops identity-less unpackaged toasts)
- Floating job window — pending / running (inferred) / completed rows; double-click a completed row to open its image; position and visibility persist
- Action feedback (flush, clear, interrupt, port changes) as transient tray tooltips
- Menu: Open UI · Start server · Stop server · Configure server · Flush cache · Clear queue · Interrupt · Job window · Change port
- Persistent `settings.json` (toggles + port), live-editable from the menu
- Piggyback integration: ComfyUI start/stop scripts can open/close it automatically

## Docs

- **[docs/USAGE.md](docs/USAGE.md)** — full manual: menu reference, settings, port behavior, integration, troubleshooting, FAQ
- **[docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)** — for setup agents: wire BrewTray into a LowAngleMuse-blueprint (or any ComfyUI portable) setup so start/stop scripts run ComfyUI headless and manage the tray

## Roadmap

- **v0.3** — denoising preview frames during sampling — *blocked on ComfyUI broadcasting execution events beyond the submitting client (v0.50 routes them per-client); revisit when upstream adds a monitor/subscribe mode*
- **v0.4** — themed tray icons: boiler/kettle or teacup with a status light (amber = offline, green = connected, steam/splash = job active); artwork may be generated through the Anima pipeline itself

## License

MIT — see [LICENSE](LICENSE). © 2026 OozeClues