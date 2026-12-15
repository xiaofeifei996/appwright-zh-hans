#!/usr/bin/env bash
# Settings screenshots via the `-settings-demo <scene>` scenes (see SettingsDemoScenario): the root screen, each key
# screen, the custom server form, Signing & Runtime, Developer and the model picker, each in light, dark and light at
# AX5 text. Every scene pushes straight to its screen; keys and lists are in memory, so there is no network.
# Writes work/dist/screens/settings-<scene>-{light,dark,ax5}.png (or $SHOTS_DIR).
#
# usage: sim-settings-screens.sh [scene ...]   (default: every scene; expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=${SETTLE:-6}
SCENES=(root-empty root-filled key-anthropic-valid key-deepseek-rejected key-brave key-brave-saved
        custom-server-empty custom-server-filled custom-server-errors custom-server-needs-attention signing-imported signing-not-imported
        signing-store-sidestore signing-store-altstore signing-store-none signing-p12-password signing-p12-error
        developer model-picker model-picker-search acknowledgements settings-locked settings-unlocked
        settings-share-runs settings-build-status settings-lab)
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
  xcrun simctl launch "$UDID" "$BUNDLE" -settings-demo "$1" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
for scene in "${SCENES[@]}"; do
  shoot "$scene" light large "settings-$scene-light"
  shoot "$scene" dark large "settings-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "settings-$scene-ax5"
done
