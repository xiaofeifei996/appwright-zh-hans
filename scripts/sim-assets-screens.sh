#!/usr/bin/env bash
# Assets screenshots (light and dark): the editor with the Assets sheet open (`-ui-demo assets`: a picture, a JSON deck,
# a sound and a note) and the chat log of a request that wrote a data file, downloaded a picture and had a download
# refused (`-ui-demo agent-chat-assets`). Writes work/dist/screens/{assets,assets-chat}-{light,dark}.png.
#
# usage: sim-assets-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  for pair in "assets:assets" "assets-chat:agent-chat-assets"; do
    name=${pair%%:*}; scene=${pair##*:}
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$scene" >/dev/null
    sleep 6
    xcrun simctl io "$UDID" screenshot "$SHOTS/$name-$mode.png" >/dev/null 2>&1
    echo "$name-$mode.png"
  done
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
