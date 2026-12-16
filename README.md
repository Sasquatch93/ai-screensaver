# AI Screensaver

A screensaver that shows what your local AI is doing: falling code, typed side branches,
moving terminal panels and a live readout of local AI servers (llama.cpp, Ollama, LM Studio,
KoboldCpp, text-generation-webui, vLLM, OpenAI-compatible), detected with read-only requests.

Godot 4.7.2, Compatibility (OpenGL) renderer. One exported binary per platform.

## How it runs

The same executable plays three roles (user arguments after `--`):

| Role | Started by | What it does |
|---|---|---|
| background (default) | user / login item / Steam | tray icon, idle watching, starts the other two |
| `--saver` | background | fullscreen screensaver (`main.tscn`) |
| `--settings` | background | settings window (`settings_ui.tscn`) |

`--start`, `--open-settings`, `--quit`, `--status` talk to a running instance over a localhost socket.

| | Tray | Idle detection | GPU preference |
|---|---|---|---|
| Linux | bundled `bin/linux/aiss-helper` (Rust, static musl, StatusNotifierItem + dbusmenu); background role runs `--headless` | ext-idle-notify-v1 (COSMIC, KDE, wlroots), then GNOME Mutter IdleMonitor, then org.freedesktop.ScreenSaver (all inside the helper) | integrated GPU via Mesa EGL + `DRI_PRIME=1` when the display is on NVIDIA (`gpu.gd`) |
| Windows | Godot StatusIndicator + PopupMenu | bundled `bin/windows/aiss-idle.exe` (GetLastInputInfo) | per-app "Power saving" GPU preference in HKCU (optional) |
| macOS | Godot StatusIndicator + PopupMenu, `LSUIElement` (no Dock icon) | `ioreg -c IOHIDSystem` HIDIdleTime every 2 s | system default |

Settings: `user://settings.json` (Linux `~/.local/share/ai-screensaver`, Windows `%APPDATA%\ai-screensaver`,
macOS `~/Library/Application Support/ai-screensaver`).

## Files

- `product.gd` — product name/version (rename: `tools/rename_product.sh "Name" slug com.studio.id`)
- `app.gd` — role dispatch, background controller, tray, idle
- `main.gd`, `matrix_rain.gd`, `scanlines.gdshader` — the screensaver
- `ai_detector.gd` — local AI auto-detection (`test_ai_detector.gd` = unit tests)
- `settings.gd`, `settings_ui.gd` — settings storage and window
- `gpu.gd`, `instance.gd` — GPU preference, single instance
- `helpers/` — helper sources; `bin/` — prebuilt helpers that get packed into the exports
- `dist/linux/ai-screensaver.sh` — Linux launcher (runs the background role headless)
- `LICENSES.md` — third-party notices (also shown in Settings > About); regenerate with `tools/gen_licenses.gd`

## Build

```
tools/build_helpers.sh            # only when helper sources change (needs cargo + musl target, zig)
GODOT=/path/to/godot-4.7.2 tools/build.sh
```
