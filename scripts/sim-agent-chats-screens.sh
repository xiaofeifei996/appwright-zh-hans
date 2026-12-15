#!/usr/bin/env bash
# Chat history screenshots (light and dark): the Chats list (the current chat plus four earlier ones), its rename alert
# and delete confirmation, and the New Chat confirmation, via the `-ui-demo agent-chats*` and `agent-newchat-confirm`
# scenes. The scenes seed the history through AgentChatArchive in the scratch store. Writes
# work/dist/screens/agent-chats-{list,rename,delete,newchat}-{light,dark}.png.
#
# usage: sim-agent-chats-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
for mode in light dark; do
  xcrun simctl ui "$UDID" appearance "$mode" >/dev/null
  for pair in agent-chats:list agent-chats-rename:rename agent-chats-delete:delete agent-newchat-confirm:newchat; do
    scene=${pair%%:*}; name=${pair##*:}
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$scene" >/dev/null
    sleep 6
    xcrun simctl io "$UDID" screenshot "$SHOTS/agent-chats-$name-$mode.png" >/dev/null 2>&1
    echo "agent-chats-$name-$mode.png"
  done
done
xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
