#!/usr/bin/env bash
# The agent chat on an install that can't register background tasks (`-ui-demo agent-chat-background-off`): a request
# running, with the note above the composer, in light, dark and light at AX5 text. The scheduler is a demo that refuses
# registration; nothing reaches the system or a provider.
# Writes work/dist/screens/background-note-{light,dark,ax5}.png (or $SHOTS_DIR).
#
# usage: sim-background-note-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
SETTLE=${SETTLE:-8}
mkdir -p "$SHOTS"

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
for look in "light large light" "dark large dark" "light accessibility-extra-extra-extra-large ax5"; do
  set -- $look
  xcrun simctl ui "$UDID" appearance "$1" >/dev/null; xcrun simctl ui "$UDID" content_size "$2" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo agent-chat-background-off >/dev/null
  sleep "$SETTLE"
  xcrun simctl io "$UDID" screenshot "$SHOTS/background-note-$3.png" >/dev/null 2>&1
  echo "background-note-$3.png"
done
