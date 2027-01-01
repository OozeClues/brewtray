# BrewTray

**A system-tray companion for [ComfyUI](https://github.com/comfyanonymous/ComfyUI)** — watch your generation queue from the tray, get a popup with the finished image, and control the server (flush cache, clear queue, interrupt, stop) without opening a browser.

A single PowerShell script with **zero dependencies** (Windows PowerShell 5.1 + built-in .NET WinForms). Native ARM64/x64. Works with any ComfyUI server — it latches onto a running default-port instance automatically, and you can point it at a custom port.

The name is a double brew: steeping tea and brewing generations. ☕

## Quick start

1. Copy this folder anywhere (or run `install.bat` → `C:\Utilities\BrewTray`).
2. Double-click **`BrewTray.vbs`** (hidden launch, no console flash).
3. Done — the tray icon appears; if ComfyUI is running it latches on immediately.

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

## License

MIT — see [LICENSE](LICENSE). © 2026 OozeClues