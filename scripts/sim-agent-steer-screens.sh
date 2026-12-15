#!/usr/bin/env bash
# Steering a running request: `-ui-demo agent-chat-steer-queued` (two added messages waiting under the live request,
# "Add to this request" in the composer), `agent-chat-steer-delivered` (an added message delivered, shown in the log between
# the tool rows) and `agent-ask` (a question waiting: the composer keeps its answer role and nothing queues), each in
# light, dark and light at AX5. Writes work/dist/screens/steer-<name>-{light,dark,ax5}.png.
#
# usage: sim-agent-steer-screens.sh   (expects the Debug app installed on work/sim-udid)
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

for pair in agent-chat-steer-queued:queued agent-chat-steer-delivered:delivered agent-ask:ask-waiting; do
  scene=${pair%%:*}; name=${pair##*:}
  shoot "$scene" light large "steer-$name-light"
  shoot "$scene" dark large "steer-$name-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "steer-$name-ax5"
done
