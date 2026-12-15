#!/usr/bin/env bash
# Run rows that drove the app (P-11) via the `-ui-demo agent-chat-steps`, `agent-chat-steps-failed` and
# `agent-chat-run-hang` scenes (see UIDemo+Steps.swift): six step sub-lines with three thumbnails, steps that went wrong
# then skipped ones, and a run with Hang and Peak notes, each in light, dark and light at AX5.
# Writes work/dist/screens/steps-<scene>-{light,dark,ax5}.png.
#
# usage: sim-agent-steps-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=6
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
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" ${SCROLL_Y:+-ui-demo-scroll-y "$SCROLL_Y"} >/dev/null
  sleep $SETTLE_SECONDS
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

for scene in agent-chat-steps agent-chat-steps-failed agent-chat-run-hang; do
  shoot "$scene" light large "steps-$scene-light"
  shoot "$scene" dark large "steps-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "steps-$scene-ax5"
  # The rows below the first screen at AX5, one page of the transcript per capture (DEBUG -ui-demo-scroll-y).
  for y in 500 1000 1500 2000; do
    SCROLL_Y=$y shoot "$scene" light accessibility-extra-extra-extra-large "steps-$scene-ax5-y$y"
  done
done
