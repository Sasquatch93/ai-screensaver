# AI Screensaver

Let this run while your local AI is working and keep up with tokens right from the screensaver.

AI Screensaver is a lightweight, full-screen Matrix-style screensaver built to run alongside local LLM servers (`llama.cpp`, Ollama, LM Studio, KoboldCpp, text-generation-webui, vLLM, and OpenAI-compatible endpoints) without interrupting your model or draining VRAM. A live readout tracks the active model, prompt processing progress, generation speed (`tok/s`), and running totals of tokens read and generated—all via read-only local requests.


Godot 4.7.2, Compatibility (OpenGL) renderer. One exported binary per platform.

## Download

Grab a ready-to-run package from the [Latest Release](https://github.com/Sasquatch93/ai-screensaver/releases/latest) (no Godot install required):

- **Linux (`x86_64`)**: extract `ai-screensaver-*-linux-x86_64.tar.gz` and run `./ai-screensaver.sh` (`--start` to launch immediately).
- **Windows (`x86_64`)**: extract `ai-screensaver-*-windows-x86_64.zip` and run `AIScreensaver.exe` *(unsigned build; SmartScreen may prompt "More info" → "Run anyway")*.
- **macOS (Universal)**: extract `ai-screensaver-*-macos.zip`, drag `AI Screensaver.app` to Applications, and right-click → Open the first time *(unsigned/unnotarized build)*.

## Photosensitive seizure warning

This screensaver contains flickering lights, flashing patterns and rapidly changing colors that may trigger seizures in people with photosensitive epilepsy. If you or anyone in your household has an epileptic condition, consult a doctor before use.

Stop using it immediately if you experience dizziness, altered vision, eye or muscle twitches, loss of awareness, disorientation, or convulsions.

If you are sensitive to flashing, turn on "Reduce flashing" in Settings. It uses smooth fades, gentle panel moves without glitches, slow color cycling, a slow typing-cursor blink and a slow, gentle shimmer of the falling text instead of flicker.

The warning is shown once before the screensaver is first used, and it stays in Settings > About.

## How it runs

The same executable plays three roles (user arguments after `--`):

| Role | Started by | What it does |
|---|---|---|
| background (default) | user / login item / Steam | tray icon, idle watching, starts the other two |
| `--saver` | background | fullscreen screensaver (`main.tscn`) |
| `--settings` | background | settings window (`settings_ui.tscn`) |

`--start`, `--open-settings`, `--quit`, `--status` talk to a running instance over a localhost socket.
`--start` starts the screensaver through the running tray app; if no tray app is running it starts the
screensaver directly without starting a tray. Bind it to a keyboard shortcut (Linux example: a COSMIC custom
shortcut running `~/.local/bin/ai-screensaver --start`, e.g. Ctrl+Alt+S). The tray menu has Settings, Pause idle
trigger and Quit; left-clicking the tray icon opens Settings. A global hotkey for Windows and macOS is not built in yet.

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

## Screenshots

The small readout shows the detected local AI, its status and speed, and total tokens read and produced. Privacy/demo mode (Settings) replaces the model name with a generic one, as shown here.

![Falling code while the local AI reads a prompt, with the readout showing a generic model name and token totals](docs/media/screenshot-1-reading-prompt.png)

![Falling code with horizontal typed branches while the local AI generates, and a bright green flickering drop](docs/media/screenshot-2-generating-branches.png)

![Typed branches carrying log-style and AI status text, with the readout showing generating speed and token totals](docs/media/screenshot-3-generating-typed-branches.png)

Demo video (11 seconds, MP4): [docs/media/demo.mp4](docs/media/demo.mp4)

## License

This project is released under the [MIT License](LICENSE). Third-party components and their
licenses are listed in [LICENSES.md](LICENSES.md).

## Support

If you find AI Screensaver useful, you can support its development with a donation:
[Donate with PayPal](https://www.paypal.com/donate/?business=47DMY8YJZGB4L&currency_code=USD).




























































