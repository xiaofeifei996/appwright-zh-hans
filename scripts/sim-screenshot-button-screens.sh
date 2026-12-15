#!/usr/bin/env bash
# Run-bar screenshot button screens in light, dark and the largest accessibility text size: the run bar over a running
# app (`-ui-demo guest-capsule`), the same with the capture error under it (`guest-capsule-error`), and the chat as it
# opens with the screenshot attached (`agent-chat-shot-draft`). Writes
# work/dist/screens/shotbtn-{capsule,capsule-error,chat}-{light,dark,ax5}.png.
#
# usage: sim-screenshot-button-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=7
mkdir -p "$SHOTS"
capture() {  # capture <suffix>
  for pair in "capsule:guest-capsule" "capsule-error:guest-capsule-error" "chat:agent-chat-shot-draft"; do
    name=${pair%%:*}; scene=${pair##*:}
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$scene" >/dev/null
    sleep "$SETTLE_SECONDS"
    xcrun simctl io "$UDID" screenshot "$SHOTS/shotbtn-$name-$1.png" >/dev/null 2>&1
    echo "shotbtn-$name-$1.png"
  done
}
xcrun simctl ui "$UDID" content_size large >/dev/null
for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  capture "$mode"
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large >/dev/null
capture ax5
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
