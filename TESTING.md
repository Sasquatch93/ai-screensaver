# Test checklist (Windows and macOS)

These builds were exported on Linux and have not been run on Windows or macOS yet.
Tick each item; note anything odd (and the log file contents) next to it.

Logs and settings live in:
- Windows: `%APPDATA%\ai-screensaver\` (`settings.json`, `logs\app.log`, `logs\godot.log`)
- macOS: `~/Library/Application Support/ai-screensaver/`

Tip: set the idle timeout to 0.5 minutes in Settings for testing, and set it back afterwards.

## Windows 10/11 (`builds/windows/AIScreensaver.exe`)

1. [ ] Copy the `builds/windows` folder somewhere (e.g. Desktop) and double-click `AIScreensaver.exe`.
   SmartScreen may warn because the exe isn't signed: More info > Run anyway.
2. [ ] No window and no taskbar button appear; a green icon shows in the notification area
   (it may sit in the hidden-icons arrow at first).
3. [ ] Right-clicking the tray icon shows the menu: Settings..., Pause idle trigger, Quit (no start entry). Left-click opens Settings.
4. [ ] `--start` (or the keyboard shortcut): fullscreen covers the taskbar; rain, typed branches, moving panels, terminal log, AI readout.
5. [ ] Moving the mouse a little, pressing a key, or clicking closes it (after ~1.5 s). Check that a key press works too,
   in case Windows didn't give the window keyboard focus.
6. [ ] Settings... opens a normal window with tabs Screensaver / Local AI / Idle & System / About.
   Change the color, Save: a running screensaver changes within ~2 s.
7. [ ] About tab shows the Godot (MIT) and Press Start 2P (OFL) credits.
8. [ ] Idle: set timeout to 0.5 min, Save, leave the PC alone: the screensaver starts by itself.
   Idle & System tab shows "Idle detection: GetLastInputInfo".
9. [ ] Pause idle trigger (checkmark) stops the auto start; unpausing brings it back.
10. [ ] With a local AI running (LM Studio, Ollama, llama.cpp ...), the readout shows its backend/model; with
    Privacy/demo mode on it shows NEURAL-MODEL-7B and the terminal lines show NEURAL-MODEL.
11. [ ] GPU (laptops/desktops with two GPUs): with "Prefer integrated / low-power GPU" on, Windows Settings > System >
    Display > Graphics lists AIScreensaver.exe as "Power saving". Task Manager > Performance shows the screensaver on the
    integrated GPU. Turning the option off removes that entry.
12. [ ] Double-clicking the exe again while it runs opens Settings, not a second tray icon.
13. [ ] Quit from the tray menu: icon disappears, no AIScreensaver.exe or aiss-idle.exe left in Task Manager.
14. [ ] CPU use while idle in the tray is near 0%; the screensaver itself stays light (Task Manager).

## macOS (`builds/macos/AIScreensaver.zip`, universal: Apple silicon + Intel)

The app is only ad-hoc signed (not notarized yet), so Gatekeeper blocks the first launch.

1. [ ] Unzip, move `AI Screensaver.app` to Applications. Right-click > Open > Open (or System Settings >
   Privacy & Security > Open Anyway). If macOS says it is "damaged": `xattr -dr com.apple.quarantine "/Applications/AI Screensaver.app"`.
2. [ ] No Dock icon, no window; a green icon appears in the menu bar.
3. [ ] Clicking it shows the menu (Start / Settings... / Pause idle trigger / Quit).
4. [ ] Start: fullscreen covers the menu bar and Dock (exclusive fullscreen, no Spaces animation).
   Mouse move / key / click closes it.
5. [ ] Settings window opens, can be focused and typed into, saves, applies live. About shows the credits.
6. [ ] Idle: timeout 0.5 min, leave the Mac alone: screensaver starts. Idle & System tab shows "ioreg HIDIdleTime".
   (Idle time is read by running `ioreg` every 2 s; check CPU stays near 0% in Activity Monitor.)
7. [ ] Pause idle trigger works; Quit removes the menu bar icon and leaves no processes behind.
8. [ ] Local AI detection + Privacy/demo mode as in the Windows list.
9. [ ] Also try once on the other CPU type if you have it (universal build).

## Both

- [ ] Nothing on screen shows your computer name, user name or folder paths (only the AI model name, which
      Privacy/demo mode hides).
