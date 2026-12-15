#!/usr/bin/env bash
# Notifications sheet screens (P-12): a project's scheduled guest notifications (soonest first, repeating ones marked)
# and the empty state, each in light, dark and light at AX5 (accessibility-extra-extra-extra-large).
# Writes work/dist/screens/notifications-<scene>-{light,dark,ax5}.png and prints each path.
#
# usage: sim-notifications-screens.sh [scene ...]   (expects the Debug app installed on work/sim-udid; default: both scenes)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=6
SCENES=(notifications-list notifications-empty)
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
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep $SETTLE_SECONDS
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$SHOTS/$4.png"
}

for scene in "${SCENES[@]}"; do
  short=${scene#notifications-}
  shoot "$scene" light large "notifications-$short-light"
  shoot "$scene" dark large "notifications-$short-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "notifications-$short-ax5"
done
