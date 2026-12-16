#!/usr/bin/env bash
# Exports all three builds into builds/ using the export presets in export_presets.cfg.
# Needs Godot 4.7.2 (GODOT=/path/to/godot, default: godot on PATH) with matching export templates.
# Rebuild helpers first with tools/build_helpers.sh if their sources changed.
set -euo pipefail
cd "$(dirname "$0")/.."
GODOT="${GODOT:-godot}"
mkdir -p builds/linux builds/windows builds/macos
"$GODOT" --headless --path . --import >/dev/null 2>&1 || true
"$GODOT" --headless --path . --export-release "Linux" builds/linux/AIScreensaver.x86_64
"$GODOT" --headless --path . --export-release "Windows" builds/windows/AIScreensaver.exe
"$GODOT" --headless --path . --export-release "macOS" builds/macos/AIScreensaver.zip
cp dist/linux/ai-screensaver.sh builds/linux/ && chmod +x builds/linux/ai-screensaver.sh builds/linux/AIScreensaver.x86_64
for d in linux windows macos; do cp LICENSES.md builds/$d/; done
ls -la builds/*/
