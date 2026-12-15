#!/usr/bin/env bash
# Choosing the model of a new chat, each scene in light, dark and light at AX5 (`agent-chat-empty`: the empty chat with its
# model button, `agent-chat-model-picker`: the model list pushed from it, `agent-chat-model-picked`: the empty chat after a
# pick), plus a contact sheet per scene. Writes $SHOTS/model-<scene>-{light,dark,ax5}.png and $SHOTS/model-<scene>.png
# (default work/dist/screens).
#
# usage: sim-agent-model-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="${SHOTS:-$ROOT/work/dist/screens}"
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

for scene in agent-chat-empty agent-chat-model-picker agent-chat-model-picked; do
  shoot "$scene" light large "model-$scene-light"
  shoot "$scene" dark large "model-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "model-$scene-ax5"
  montage "$SHOTS/model-$scene-light.png" "$SHOTS/model-$scene-dark.png" "$SHOTS/model-$scene-ax5.png" -tile x1 \
    -geometry 600x1305+8+0 -background '#808080' -font /System/Library/Fonts/Helvetica.ttc "$SHOTS/model-$scene.png"
done
