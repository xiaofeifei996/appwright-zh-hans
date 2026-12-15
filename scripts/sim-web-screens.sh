#!/usr/bin/env bash
# Web reading and search screens: the Brave Search key screen (`-settings-demo key-brave`, empty and saved) in light, dark
# and an accessibility text size, and the chat feed rows for a request that searched and read pages.
# Writes work/dist/screens/web-*.png.
#
# usage: sim-web-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=4
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <mode> <content size> <scene> <file>   (a settings scene is "settings:<scene>")
  xcrun simctl ui "$UDID" appearance "$1" >/dev/null
  xcrun simctl ui "$UDID" content_size "$2" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  case "$3" in
    settings:*) xcrun simctl launch "$UDID" "$BUNDLE" -settings-demo "${3#settings:}" >/dev/null ;;
    *) xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$3" >/dev/null ;;
  esac
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4" >/dev/null 2>&1
  echo "$4"
}

shoot light large settings:key-brave web-settings-key-light.png
shoot dark large settings:key-brave web-settings-key-dark.png
shoot light accessibility-extra-extra-extra-large settings:key-brave web-settings-key-ax5.png
shoot light large settings:key-brave-saved web-settings-key-saved-light.png
shoot dark large settings:key-brave-saved web-settings-key-saved-dark.png
shoot light large agent-chat-web web-feed-light.png
shoot dark large agent-chat-web web-feed-dark.png
shoot light accessibility-extra-extra-extra-large agent-chat-web web-feed-ax5.png
