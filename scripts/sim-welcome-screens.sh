#!/usr/bin/env bash
# First-run screenshots via the `-welcome-demo <scene>` scenes (see WelcomeDemoScenario): the three welcome steps, a
# key screen pushed inside the flow, and the "Add an API key" sheet, each in light, dark, light at AX5 text, and light
# at AX5 opened at the end of the screen. The SDK model, keys and lists are in memory: nothing downloads, nothing
# reaches a provider, and the app's own "seen the welcome" flag is never touched.
# Writes work/dist/screens/welcome-<scene>-{light,dark,ax5,ax5-bottom}.png (or $SHOTS_DIR) and, with ImageMagick's
# montage, one contact sheet per scene, welcome-<scene>-sheet.png.
#
# usage: sim-welcome-screens.sh [scene ...]   (default: every scene; expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=${SETTLE:-6}
SCENES=(welcome sdk agent agent-key-saved agent-key-screen add-key add-key-model)
[ $# -gt 0 ] && SCENES=("$@")
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <scene> <appearance> <content size> <file name> [extra launch argument]
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -welcome-demo "$1" -sdk-missing ${5:+"$5"} >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
AX5=accessibility-extra-extra-extra-large
for scene in "${SCENES[@]}"; do
  shoot "$scene" light large "welcome-$scene-light"
  shoot "$scene" dark large "welcome-$scene-dark"
  shoot "$scene" light "$AX5" "welcome-$scene-ax5"
  shoot "$scene" light "$AX5" "welcome-$scene-ax5-bottom" -welcome-demo-scroll-bottom
done

command -v montage >/dev/null || { echo "montage (ImageMagick) not found; skipping contact sheets" >&2; exit 0; }
FONT=/System/Library/Fonts/Supplemental/Arial.ttf  # montage needs a font even without labels
for scene in "${SCENES[@]}"; do
  montage +set label -font "$FONT" "$SHOTS/welcome-$scene-light.png" "$SHOTS/welcome-$scene-dark.png" \
    "$SHOTS/welcome-$scene-ax5.png" "$SHOTS/welcome-$scene-ax5-bottom.png" \
    -tile 4x1 -geometry +24+0 -background '#808080' -resize 50% "$SHOTS/welcome-$scene-sheet.png"
  echo "welcome-$scene-sheet.png"
done
