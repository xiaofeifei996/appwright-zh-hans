#!/usr/bin/env bash
# Agent questions screenshots (light and dark): the chat sheet with a request paused on two questions, one answered
# and one left to the agent, via the `-ui-demo agent-ask` scene. Writes work/dist/screens/agent-ask-{light,dark}.png.
#
# usage: sim-agent-ask-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
for mode in light dark; do
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo agent-ask >/dev/null
  sleep 5
  xcrun simctl io "$UDID" screenshot "$SHOTS/agent-ask-$mode.png" >/dev/null 2>&1
  echo "agent-ask-$mode.png"
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
