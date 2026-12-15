#!/usr/bin/env bash
# Apps home screen screenshots, light and dark, via the -ui-demo scenes apps-grid, apps-empty and edit-icon.
# Writes work/dist/screens/home-<scene>-<mode>.png.
#
# No long-press menu shot: simctl can't long-press, and idb's HID needs SimulatorKit.framework, which Xcode 27 no
# longer ships. There is deliberately no stand-in scene (a faked menu is not the real thing).
#
# usage: sim-home-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=9                      # apps-grid launches an app on the stub runtime and backgrounds it first
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  for scene in apps-grid apps-empty edit-icon; do
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$scene" >/dev/null
    sleep "$SETTLE"
    xcrun simctl io "$UDID" screenshot "$SHOTS/home-$scene-$mode.png" >/dev/null 2>&1
    echo "home-$scene-$mode.png"
  done
done
