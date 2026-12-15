#!/usr/bin/env bash
# Providers screenshots via the `-settings-demo <scene>` scenes (see SettingsDemoScenario): Settings with nothing set and
# with keys in every state (valid, rejected, offline with a cached list, a custom server), a provider's key screen
# (rejected), the custom server form with field errors, and the grouped model picker with and without search. Each in light, dark and light at AX5 text. Keys and model lists are in memory: no network.
# Writes work/dist/screens/agent-providers-*.png (or $SHOTS_DIR).
#
# usage: sim-agent-providers-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=6
mkdir -p "$SHOTS"

shoot() {  # shoot <scene> <appearance> <content size> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -settings-demo "$1" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

for scene in root-empty root-filled key-deepseek-rejected custom-server-errors model-picker model-picker-search; do
  shoot "$scene" light large "agent-providers-$scene-light"
  shoot "$scene" dark large "agent-providers-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "agent-providers-$scene-ax5"
done

xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
