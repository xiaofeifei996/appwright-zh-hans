#!/usr/bin/env bash
# Attachment screenshots in light, dark and the largest accessibility text size: the chat composer with two files
# attached and one refused, caption showing (`-ui-demo agent-chat-attachments`); the same after a send carried files, so
# no caption (`agent-chat-attachments-seen`); and the Assets sheet with its "In the app" and "Attached in chat" sections
# (`assets-attachments`). Writes work/dist/screens/attach-{chat,chat-seen,assets}-{light,dark,ax5}.png.
# The Add menu (Photos / Files) can't be opened by a launch argument, so it has no scene.
#
# usage: sim-attachment-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE_SECONDS=6
mkdir -p "$SHOTS"
capture() {  # capture <suffix>
  for pair in "chat:agent-chat-attachments" "chat-seen:agent-chat-attachments-seen" "chat-pasted:agent-chat-attachments-pasted" "assets:assets-attachments"; do
    name=${pair%%:*}; scene=${pair##*:}
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$scene" >/dev/null
    sleep "$SETTLE_SECONDS"
    xcrun simctl io "$UDID" screenshot "$SHOTS/attach-$name-$1.png" >/dev/null 2>&1
    echo "attach-$name-$1.png"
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
