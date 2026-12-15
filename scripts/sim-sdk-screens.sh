#!/usr/bin/env bash
# iOS SDK screenshots (a fake 27.3 and 27.1 beside the real 27.2 in the list scenes) via the `-settings-demo sdk-*` scenes (see SettingsDemoScenario): the first-launch sheet, an out
# of date SDK, a download and a paused one, three failures, the installed screen and its Signing & Runtime row, the version list, and the delete confirmation (used by projects / the default), each in
# light, dark and light at AX5 text. The SDK model is in memory, so nothing downloads.
# Writes work/dist/screens/sdk-<scene>-{light,dark,ax5}.png (or $SHOTS_DIR) and one contact sheet per scene,
# sdk-<scene>-sheet.png, with ImageMagick's montage.
#
# usage: sim-sdk-screens.sh [scene ...]   (default: every scene; expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCENES=(sdk-missing sdk-outdated sdk-downloading sdk-paused sdk-error-session sdk-error-storage sdk-error-import
        sdk-installed sdk-installed-row sdk-missing-row sdk-list sdk-delete-used sdk-delete-default)
# Plus the missing-SDK sheet Run opens over a project (sdk-missing-project: 27.3 can be downloaded; sdk-missing-uncataloged: 27.0 can't),
# as settings-<scene>-*.png. Plus the editor without the SDK (Run off, "Get the iOS SDK" strip) as settings-sdk-project-notice-*.png, unless scenes are named.
NOTICE=1
SHEETS=(sdk-missing-project sdk-missing-uncataloged)
if [ $# -gt 0 ]; then  # sdk-project-notice and the missing-SDK sheets may be named alongside settings scenes
  NOTICE=0; SCENES=(); SHEETS=()
  for scene in "$@"; do
    case "$scene" in
      sdk-project-notice) NOTICE=1 ;;
      sdk-missing-project|sdk-missing-uncataloged) SHEETS+=("$scene") ;;
      *) SCENES+=("$scene") ;;
    esac
  done
fi
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
export SHOTS_DIR="$SHOTS"
[ ${#SCENES[@]} -gt 0 ] && "$ROOT/scripts/sim-settings-screens.sh" "${SCENES[@]}"
sheet_version() { [ "$1" = sdk-missing-project ] && echo 27.3 || echo 27.0; }
if [ ${#SHEETS[@]} -gt 0 ]; then
  UDID=$(cat "$ROOT/work/sim-udid"); BUNDLE=studio.blackpaw.appwright
  for scene in "${SHEETS[@]}"; do
    for look in "light large light" "dark large dark" "light accessibility-extra-extra-extra-large ax5"; do
      set -- $look
      xcrun simctl ui "$UDID" appearance "$1" >/dev/null; xcrun simctl ui "$UDID" content_size "$2" >/dev/null
      xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
      xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo editor -missing-sdk-project "$(sheet_version "$scene")" >/dev/null
      sleep "${SETTLE:-8}"
      xcrun simctl io "$UDID" screenshot "$SHOTS/settings-$scene-$3.png" >/dev/null 2>&1
      echo "settings-$scene-$3.png"
    done
    SCENES+=("$scene")
  done
  xcrun simctl ui "$UDID" appearance light >/dev/null; xcrun simctl ui "$UDID" content_size large >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
fi
if [ "$NOTICE" = 1 ]; then
  UDID=$(cat "$ROOT/work/sim-udid"); BUNDLE=studio.blackpaw.appwright
  for look in "light large light" "dark large dark" "light accessibility-extra-extra-extra-large ax5"; do
    set -- $look
    xcrun simctl ui "$UDID" appearance "$1" >/dev/null; xcrun simctl ui "$UDID" content_size "$2" >/dev/null
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo editor -sdk-missing >/dev/null
    sleep "${SETTLE:-8}"
    xcrun simctl io "$UDID" screenshot "$SHOTS/settings-sdk-project-notice-$3.png" >/dev/null 2>&1
    echo "settings-sdk-project-notice-$3.png"
  done
  xcrun simctl ui "$UDID" appearance light >/dev/null; xcrun simctl ui "$UDID" content_size large >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  SCENES+=(sdk-project-notice)
fi
command -v montage >/dev/null || { echo "montage (ImageMagick) not found; skipping contact sheets" >&2; exit 0; }
FONT=/System/Library/Fonts/Supplemental/Arial.ttf  # montage needs a font even without labels
for scene in "${SCENES[@]}"; do
  montage +set label -font "$FONT" "$SHOTS/settings-$scene-light.png" "$SHOTS/settings-$scene-dark.png" "$SHOTS/settings-$scene-ax5.png" \
    -tile 3x1 -geometry +24+0 -background '#808080' -resize 50% "$SHOTS/$scene-sheet.png"
  echo "$scene-sheet.png"
done
