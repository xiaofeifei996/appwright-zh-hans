#!/usr/bin/env bash
# Crash notice and Show log sheet screenshots, light and dark, via the -ui-demo scenes crash-notice and crash-log.
# Writes work/dist/screens/crash-{notice,log}-{light,dark}.png.
#
# usage: sim-crash-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=8                      # the stub build walks its phases before the notice appears
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  for scene in notice log; do
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "crash-$scene" >/dev/null
    sleep "$SETTLE"
    xcrun simctl io "$UDID" screenshot "$SHOTS/crash-$scene-$mode.png" >/dev/null 2>&1
    echo "crash-$scene-$mode.png"
  done
done
