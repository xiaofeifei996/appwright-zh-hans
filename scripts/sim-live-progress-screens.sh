#!/usr/bin/env bash
# Live-progress screenshots via the `-ui-demo agent-live-{writing,error,fixed}` scenes (see AgentLiveProgressDemo): the
# chat's live request at each moment in light, dark and light at AX5 text. Writes
# work/dist/screens/agent-live-<stage>-{light,dark,ax5}.png.
#
# usage: sim-live-progress-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=4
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

for stage in writing error fixed; do
  shoot "agent-live-$stage" light large "agent-live-$stage-light"
  shoot "agent-live-$stage" dark large "agent-live-$stage-dark"
  shoot "agent-live-$stage" light accessibility-extra-extra-extra-large "agent-live-$stage-ax5"
done
