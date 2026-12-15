#!/usr/bin/env bash
# Export sheet screenshots via the -ui-demo scenes export-sheet, export-sheet-progress and
# export-sheet-error and export-sheet-ready (both handoff buttons): light, dark and AX5 (the real accessibility text size, set through simctl).
# Writes work/dist/screens/export-{sheet,progress,error,ready,altstore}-{light,dark,ax5}.png.
#
# usage: sim-export-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=9
AX5=accessibility-extra-extra-extra-large
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shot() {  # shot <scene> <name> <appearance> <content size>
  xcrun simctl ui "$UDID" appearance "$3" >/dev/null
  xcrun simctl ui "$UDID" content_size "$4" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/export-$2.png" >/dev/null 2>&1
  echo "export-$2.png"
}
for scene in "sheet:export-sheet" "progress:export-sheet-progress" "error:export-sheet-error" "ready:export-sheet-ready" "altstore:export-sheet-altstore"; do
  name=${scene%%:*}; id=${scene#*:}
  shot "$id" "$name-light" light large
  shot "$id" "$name-dark" dark large
  shot "$id" "$name-ax5" light "$AX5"
done
