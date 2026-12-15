#!/usr/bin/env bash
# Agent-check screenshots via the `-ui-demo agent-check*` scenes (see AgentCheckDemo): the banner while Claude checks
# the app (light, dark, and light at AX5 text), the Done hand-over (light, dark), and the chat toast after a check
# that closed the app ("Check finished", "Check found a problem"), and the banner while the agent drives the app's
# steps (light, dark, AX5). Writes work/dist/screens/agent-check-*.png.
#
# usage: sim-agent-check-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=7
mkdir -p "$SHOTS"

shoot() {  # shoot <scene> <appearance> <content size> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep $SETTLE_SECONDS
  xcrun simctl io "$UDID" screenshot "$SHOTS/$4.png" >/dev/null 2>&1
  echo "$4.png"
}

shoot agent-check light large agent-check-checking-light
shoot agent-check dark large agent-check-checking-dark
shoot agent-check light accessibility-extra-extra-extra-large agent-check-checking-ax5
shoot agent-check-driving light large agent-check-driving-light
shoot agent-check-driving dark large agent-check-driving-dark
shoot agent-check-driving light accessibility-extra-extra-extra-large agent-check-driving-ax5
shoot agent-check-done light large agent-check-done-light
shoot agent-check-done dark large agent-check-done-dark
shoot agent-check-toast light large agent-check-toast-finished
shoot agent-check-toast-problem light large agent-check-toast-problem

xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
