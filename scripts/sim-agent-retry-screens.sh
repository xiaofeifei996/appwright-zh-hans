#!/usr/bin/env bash
# The failed-request card with its Retry button (`-ui-demo agent-chat-retry`: one request that failed on an API error,
# seeded the way a relaunch finds it), in light, dark and light at AX5.
# Writes work/dist/screens/retry-agent-chat-retry-{light,dark,ax5}.png.
#
# usage: sim-agent-retry-screens.sh   (expects the Debug app installed on work/sim-udid)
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

scene=agent-chat-retry
shoot "$scene" light large "retry-$scene-light"
shoot "$scene" dark large "retry-$scene-dark"
shoot "$scene" light accessibility-extra-extra-extra-large "retry-$scene-ax5"
