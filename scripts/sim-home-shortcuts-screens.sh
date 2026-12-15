#!/usr/bin/env bash
# Add to Home Screen sheet screenshots via the -ui-demo scene add-to-home: light, dark and AX5 (the real accessibility
# text size, set through simctl). Writes work/dist/screens/hs-sheet-{light,dark,ax5}.png, plus -end variants scrolled to the bottom.
#
# usage: sim-home-shortcuts-screens.sh   (expects the Debug app installed on work/sim-udid)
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

shot() {  # shot <name> <appearance> <content size> [extra launch args]
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo add-to-home ${4:-} >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/hs-sheet-$1.png" >/dev/null 2>&1
  echo "hs-sheet-$1.png"
}
shot light light large
shot dark dark large
shot ax5 light "$AX5"
shot light-end light large -scroll-end
shot ax5-end light "$AX5" -scroll-end
