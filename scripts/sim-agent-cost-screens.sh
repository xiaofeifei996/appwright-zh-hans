#!/usr/bin/env bash
# The chat header's cost total, each scene in light, dark and light at AX5 (`agent-chat-history`: priced, `agent-chat-cost-partial`:
# "≥ $0.06", `agent-chat-cost-tiny`: "<$0.01", `agent-chat-running`: live while a request runs), plus a contact sheet per scene.
# Writes $SHOTS/cost-<scene>-{light,dark,ax5}.png and $SHOTS/cost-<scene>.png (default work/dist/screens).
#
# usage: sim-agent-cost-screens.sh   (expects the Debug app installed on work/sim-udid)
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

for scene in agent-chat-history agent-chat-cost-partial agent-chat-cost-tiny agent-chat-running; do
  shoot "$scene" light large "cost-$scene-light"
  shoot "$scene" dark large "cost-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "cost-$scene-ax5"
  montage "$SHOTS/cost-$scene-light.png" "$SHOTS/cost-$scene-dark.png" "$SHOTS/cost-$scene-ax5.png" -tile x1 \
    -geometry 600x1305+8+0 -background '#808080' -font /System/Library/Fonts/Helvetica.ttc "$SHOTS/cost-$scene.png"
done
