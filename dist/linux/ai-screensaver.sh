#!/bin/sh
# Linux launcher for the exported build. Starts the tray/idle background role headless
# (no window); the screensaver and settings windows are separate processes it spawns.
#   ./ai-screensaver.sh            start (or open Settings if already running)
#   ./ai-screensaver.sh --start    start the screensaver now
#   ./ai-screensaver.sh --quit     quit the running app
# GPU: when the display runs on an NVIDIA card and an integrated AMD/Intel GPU exists,
# the screensaver renders on the integrated GPU (Mesa EGL + DRI_PRIME=1, see gpu.gd).
# Set AISS_GPU=default to disable, AISS_DISPLAY=x11 to force XWayland/X11.
HERE=$(dirname "$(readlink -f "$0")")
BIN="$HERE/AIScreensaver.x86_64"
case "$1" in
  --start|--quit|--status|--open-settings) exec "$BIN" --headless -- "$@" ;;
esac
exec "$BIN" --headless -- "$@"
