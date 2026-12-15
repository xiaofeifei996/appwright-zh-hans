#!/usr/bin/env bash
# Agent replies on request cards: `-ui-demo agent-chat-answer` (an answered question: "Answer" card with a Markdown reply)
# and `agent-chat-built-reply` (an "App Built" card with the agent's summary as its reply), each in light, dark and light
# at AX5. Writes work/dist/screens/reply-<scene>-{light,dark,ax5}.png.
#
# usage: sim-agent-reply-screens.sh   (expects the Debug app installed on work/sim-udid)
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
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep $SETTLE_SECONDS
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

for scene in agent-chat-answer agent-chat-built-reply; do
  shoot "$scene" light large "reply-$scene-light"
  shoot "$scene" dark large "reply-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "reply-$scene-ax5"
done
