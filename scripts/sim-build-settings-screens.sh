#!/usr/bin/env bash
# Build Settings screenshots (per-app build settings): the project's ⋯ → Build Settings sheet via `-ui-demo`, in light,
# dark and light at AX5 (accessibility-extra-extra-extra-large), plus AX5 scrolled to the end so the custom flags show.
# Scenes: build-settings (defaults), build-settings-swift6 (Swift 6 with two flags and a rejected flag name) and
# build-settings-sdk (a project on iOS 27.3, a fake second SDK that isn't installed).
# Writes work/dist/screens/<scene>-{light,dark,ax5,ax5-bottom}.png and prints each path.
#
# usage: sim-build-settings-screens.sh [scene ...]   (expects the Debug app installed on work/sim-udid; default: every scene)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE_SECONDS=${SETTLE:-6}
SCENES=(build-settings build-settings-swift6 build-settings-sdk)
[ $# -gt 0 ] && SCENES=("$@")
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <scene> <appearance> <content size> <file name> [extra launch args]
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" ${5:+"$5"} >/dev/null
  sleep "$SETTLE_SECONDS"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$SHOTS/$4.png"
}

for scene in "${SCENES[@]}"; do
  shoot "$scene" light large "$scene-light"
  shoot "$scene" dark large "$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "$scene-ax5"
  shoot "$scene" light accessibility-extra-extra-extra-large "$scene-ax5-bottom" -ui-demo-scroll-bottom
done
