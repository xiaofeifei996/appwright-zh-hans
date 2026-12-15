#!/usr/bin/env bash
# Packages sheet screenshots: empty, list, an add in progress and a failed add (`-ui-demo packages-empty|list|adding|error`),
# each in light, dark and accessibility-extra-extra-extra-large text. Writes
# work/dist/screens/packages-<scene>-{light,dark,ax5}.png (12 files).
#
# usage: sim-packages-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
shoot() { # name scene
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$2" >/dev/null
  sleep 6
  xcrun simctl io "$UDID" screenshot "$SHOTS/$1.png" >/dev/null 2>&1
  echo "$1.png"
}
for variant in light dark ax5; do
  case $variant in
    light) xcrun simctl ui "$UDID" appearance light >/dev/null; xcrun simctl ui "$UDID" content_size large >/dev/null ;;
    dark)  xcrun simctl ui "$UDID" appearance dark >/dev/null;  xcrun simctl ui "$UDID" content_size large >/dev/null ;;
    ax5)   xcrun simctl ui "$UDID" appearance light >/dev/null; xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large >/dev/null ;;
  esac
  for scene in empty list adding error; do shoot "packages-$scene-$variant" "packages-$scene"; done
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
