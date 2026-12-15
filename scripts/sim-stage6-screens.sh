#!/usr/bin/env bash
# Stage 6 settings screenshots (light and dark): the Settings root and Acknowledgements, via the -settings-demo scenes.
# Writes work/dist/screens/stage6-{settings,acknowledgements}-{light,dark}.png.
#
# usage: sim-stage6-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
for pair in settings:root-filled acknowledgements:acknowledgements; do
  name=${pair%%:*}; scene=${pair##*:}
  for mode in light dark; do
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
    xcrun simctl launch "$UDID" "$BUNDLE" -settings-demo "$scene" >/dev/null
    sleep 4
    xcrun simctl io "$UDID" screenshot "$SHOTS/stage6-$name-$mode.png" >/dev/null 2>&1
    echo "stage6-$name-$mode.png"
  done
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
