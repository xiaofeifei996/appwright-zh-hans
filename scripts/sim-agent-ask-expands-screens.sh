#!/usr/bin/env bash
# Questions expand the sheet. `-ui-demo agent-chat-empty` opens the chat at medium height (before);
# `-ui-demo agent-ask-arrives` opens it at medium with questions waiting, and it must come up at full height (after).
# Writes work/dist/screens/agent-ask-expands-{before,after}.png.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
mkdir -p "$SHOTS"
for pair in before:agent-chat-empty after:agent-ask-arrives; do
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "${pair#*:}" >/dev/null
  sleep 5
  xcrun simctl io "$UDID" screenshot "$SHOTS/agent-ask-expands-${pair%%:*}.png" >/dev/null 2>&1
done
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
