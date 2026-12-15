#!/usr/bin/env bash
# Project-tool screens: the Notes sheet (filled, empty, locked while the agent runs), the Checkpoints sheet and the New
# Project template picker, each in light, dark and light at AX5 (accessibility-extra-extra-extra-large).
# Writes work/dist/screens/tools-<scene>-{light,dark,ax5}.png and prints each path.
#
# usage: sim-project-tools-screens.sh [scene ...]   (expects the Debug app installed on work/sim-udid; default: all scenes)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=6
SCENES=(project-notes project-notes-empty project-notes-locked template-picker checkpoints checkpoints-locked checkpoints-empty)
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
  shoot "$scene" light large "tools-$scene-light"
  shoot "$scene" dark large "tools-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "tools-$scene-ax5"
done
