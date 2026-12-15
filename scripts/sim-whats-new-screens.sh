#!/usr/bin/env bash
# What's New screenshots via the `-whats-new-demo <scene>` scenes (see WhatsNewDemoScenario): the launch sheet with one
# entry (single) or three (multi), and the Settings history, each in light, dark, and light at AX5 text. The entries
# are fake and the app's own "last seen build" is never touched.
# Writes work/dist/screens/whats-new-<scene>-{light,dark,ax5}.png (or $SHOTS_DIR).
#
# usage: sim-whats-new-screens.sh [scene ...]   (default: every scene; expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=${SETTLE:-6}
SCENES=(single multi history)
[ $# -gt 0 ] && SCENES=("$@")
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <scene> <appearance> <content size> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -whats-new-demo "$1" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
AX5=accessibility-extra-extra-extra-large
for scene in "${SCENES[@]}"; do
  shoot "$scene" light large "whats-new-$scene-light"
  shoot "$scene" dark large "whats-new-$scene-dark"
  shoot "$scene" light "$AX5" "whats-new-$scene-ax5"
done
