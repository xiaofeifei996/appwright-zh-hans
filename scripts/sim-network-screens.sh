#!/usr/bin/env bash
# Network access screenshots: the approval card (`-ui-demo agent-network-ask`) in light, dark and at the largest
# accessibility text size (AX5), and the Network Access list (`-ui-demo network-access`) in light and dark.
# Writes work/dist/screens/network-{approval-light,approval-dark,approval-ax5,list-light,list-dark}.png.
#
# usage: sim-network-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"

shoot() {  # name scene appearance content_size
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" appearance "$3" >/dev/null
  xcrun simctl ui "$UDID" content_size "$4" >/dev/null
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$2" >/dev/null
  sleep 6
  xcrun simctl io "$UDID" screenshot "$SHOTS/network-$1.png" >/dev/null 2>&1
  echo "network-$1.png"
}

shoot approval-light agent-network-ask light large
shoot approval-dark agent-network-ask dark large
shoot approval-ax5 agent-network-ask light accessibility-extra-extra-extra-large
shoot list-light network-access light large
shoot list-dark network-access dark large
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
