#!/usr/bin/env bash
# Agent chat feed screenshots: the in-card turn headers and bottom-following while the agent streams a file.
#
# Headers: `-ui-demo agent-live-error` (a live request's log) and `agent-chat-assets` (a finished request's expanded
# log in the sheet), each in light, dark and light at AX5. Writes work/dist/screens/hdr-<scene>-{light,dark,ax5}.png.
# `agent-chat-screenshot` (a run row with a screenshot thumbnail) writes shot-feed-{light,dark,ax5}.png the same way.
#
# With IDB_COMPANION=host:port (an idb companion for work/sim-udid that can send touches) it also scrolls the AX5
# chat down to the first turn header (hdr-agent-chat-assets-ax5-scrolled.png) and checks scrolling:
# `-ui-demo agent-chat-streaming` streams three long files; the script swipes the feed up mid-write, checks it stays
# put, then swipes back to the bottom and checks it follows again. Writes work/dist/screens/scroll-*.png.
#
# usage: [IDB_COMPANION=localhost:10883] sim-agent-feed-screens.sh   (expects the Debug app installed on work/sim-udid)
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

launch() {  # launch <scene>
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
}

capture() {  # capture <file name>
  xcrun simctl io "$UDID" screenshot "$SHOTS/$1.png" >/dev/null 2>&1
  echo "$1.png"
}

shoot() {  # shoot <scene> <appearance> <content size> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  launch "$1"
  sleep $SETTLE_SECONDS
  capture "$4"
}

for scene in agent-live-error agent-chat-assets; do
  shoot "$scene" light large "hdr-$scene-light"
  shoot "$scene" dark large "hdr-$scene-dark"
  shoot "$scene" light accessibility-extra-extra-extra-large "hdr-$scene-ax5"
done

# The run row's screenshot thumbnail (and a blank one without): shot-feed-{light,dark,ax5}.png.
shoot agent-chat-screenshot light large shot-feed-light
shoot agent-chat-screenshot dark large shot-feed-dark
shoot agent-chat-screenshot light accessibility-extra-extra-extra-large shot-feed-ax5

[ -n "${IDB_COMPANION:-}" ] || { echo "IDB_COMPANION unset: skipping the AX5 scrolled header and the scroll check"; exit 0; }
swipe() { idb --companion "$IDB_COMPANION" ui swipe "$@"; }

# At AX5 the first turn header sits below the fold: scroll it into view (slowly, so the list doesn't fling).
xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large >/dev/null
launch agent-chat-assets
sleep $SETTLE_SECONDS
swipe 200 700 200 200 --duration 1.5
sleep 1.5; capture hdr-agent-chat-assets-ax5-scrolled
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
launch agent-chat-streaming
sleep 8; capture scroll-1-following
swipe 200 420 200 780 --duration 0.4      # drag the feed down: scroll up, away from the bottom
sleep 2.5; capture scroll-2-scrolled-up
sleep 3; capture scroll-3-still-up       # writes kept landing; the feed must not have moved
swipe 200 780 200 150 --duration 0.3; sleep 0.4; swipe 200 780 200 150 --duration 0.3
sleep 1.5; capture scroll-4-back-at-bottom
sleep 3; capture scroll-5-following      # the next write streams in view
