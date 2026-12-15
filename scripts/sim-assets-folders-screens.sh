#!/usr/bin/env bash
# Assets sheet folder screenshots on work/sim-udid: collapsed (`assets`), expanded, the folder actions (a stand-in popover:
# launch arguments can't open the system context menu), the Move to… picker, the non-empty folder delete confirmation,
# and the expanded sheet and picker at the largest accessibility text size. Writes PNGs to work/screens/resources-1b/.
#
# usage: sim-assets-folders-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/screens/resources-1b"
mkdir -p "$OUT"
shot() {  # scene name
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep 7
  xcrun simctl io "$UDID" screenshot "$OUT/$2.png" >/dev/null 2>&1
  echo "$2.png"
}
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
shot assets 01-collapsed
shot assets-expanded 02-expanded
shot assets-folder-menu 03-folder-menu
shot assets-move 04-move
shot assets-delete-folder 05-delete-folder
xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large >/dev/null
shot assets-expanded 06-expanded-ax5
shot assets-move 07-move-ax5
shot assets-delete-folder 08-delete-folder-ax5
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
