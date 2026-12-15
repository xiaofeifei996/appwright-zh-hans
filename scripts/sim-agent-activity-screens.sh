#!/usr/bin/env bash
# The agent's Live Activity layouts (lock screen, Dynamic Island expanded/compact/minimal) in light and dark, via
# `-ui-demo agent-activity`, plus the same at an accessibility text size (`agent-activity-large`, with each card's height
# against the system's 160 pt cap). Writes work/dist/screens/agent-activity-{light,dark}.png and agent-activity-large-light.png.
#
# usage: sim-agent-activity-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=4
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

shoot() {  # shoot <mode> <scene> <file>
  xcrun simctl ui "$UDID" appearance "$1" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$2" >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$3" >/dev/null 2>&1
  echo "$3"
}

shoot light agent-activity agent-activity-light.png
shoot dark agent-activity agent-activity-dark.png
shoot light agent-activity-large agent-activity-large-light.png
