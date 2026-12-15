#!/usr/bin/env bash
# Eval-screen screenshots via the `-ui-demo agent-eval*` scenes (see AgentEvalDemo): the intro with repetitions, model
# and budget (and its confirmation alert), a run in progress, a run stopped at its budget, the finished summary, and the Export Results share
# sheet, each in light, dark and light at AX5 text. Every scene replays scripted backends and a stub app runner, so no
# network, key or guest is involved. It also checks the exported zip holds eval.json, each run's agent.json and a
# screenshot. Writes work/dist/screens/agent-eval-*.png (or $SHOTS_DIR).
#
# usage: sim-agent-eval-screens.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS=${SHOTS_DIR:-"$ROOT/work/dist/screens"}
INTRO_SETTLE=7
RUN_SETTLE=30   # six scripted runs at about 4 s each
mkdir -p "$SHOTS"

shoot() {  # shoot <scene> <appearance> <content size> <settle seconds> <file name>
  xcrun simctl ui "$UDID" appearance "$2" >/dev/null
  xcrun simctl ui "$UDID" content_size "$3" >/dev/null
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  sleep "$4"
  xcrun simctl io "$UDID" screenshot "$SHOTS/$5.png" >/dev/null 2>&1
  echo "$5.png"
}

each_look() {  # each_look <scene> <settle seconds> <file stem>
  shoot "$1" light large "$2" "$3-light"
  shoot "$1" dark large "$2" "$3-dark"
  shoot "$1" light accessibility-extra-extra-extra-large "$2" "$3-ax5"
}

each_look agent-eval "$INTRO_SETTLE" agent-eval-intro
shoot agent-eval-confirm light large "$INTRO_SETTLE" agent-eval-confirm-light
each_look agent-eval-running "$RUN_SETTLE" agent-eval-running
each_look agent-eval-capped "$RUN_SETTLE" agent-eval-capped
each_look agent-eval-summary "$RUN_SETTLE" agent-eval-summary
each_look agent-eval-export "$RUN_SETTLE" agent-eval-export

# The export scene zipped the results into the app's tmp folder: check what went in.
DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
ZIP=$(ls -t "$DATA"/tmp/*-eval.zip 2>/dev/null | head -1 || true)
[ -n "$ZIP" ] || { echo "FAIL: no eval zip in $DATA/tmp"; exit 1; }
LISTING=$(unzip -Z1 "$ZIP")
echo "$LISTING" | grep -q 'eval.json$' || { echo "FAIL: zip has no eval.json"; exit 1; }
echo "$LISTING" | grep -q 'agent.json$' || { echo "FAIL: zip has no agent.json"; exit 1; }
echo "$LISTING" | grep -q 'shot.jpg$' || { echo "FAIL: zip has no screenshot"; exit 1; }
echo "zip ok: $(echo "$LISTING" | wc -l | tr -d ' ') files"

xcrun simctl ui "$UDID" appearance light >/dev/null
xcrun simctl ui "$UDID" content_size large >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
