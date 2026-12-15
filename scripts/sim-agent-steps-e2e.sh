#!/usr/bin/env bash
# Agent-drives-the-app e2e (P-11): launch the installed Debug app with -agent-steps-e2e (AgentStepsE2E.swift). A scripted
# agent builds a tiny app, then runs it four times on the stub guest, which draws FixtureGuestApp and answers the steps
# with the shipping act handler: a launch screenshot, the flow steps, the form steps, and a run that hangs. The verdict
# (AgentE2EStepsEvidence) checks the statuses, the toggles flipping, the alert's modal tree, the images, the Logs and
# hang lines, the feed and the banner. Screenshots the banner during a step and the feed afterwards to
# work/dist/screens/, copies results to work/dist/sim-runs/agent-steps-e2e/ and prints the verdict. No network, no key.
#
# usage: sim-agent-steps-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/agent-steps-e2e"
SHOTS="$ROOT/work/dist/screens"
POLL_SECONDS=0.2
MAX_POLLS=1500

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/agent-steps-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
mkdir -p "$SHOTS"
xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
# A system alert left up in SpringBoard (an unanswered permission prompt survives its app's exit) keeps UIKit from
# marking the guest's own alert modal, so the form run's alert tree also lists the screen behind it. With the app
# gone, the home screen shows buttons only; any text is such an alert. Reboot the simulator to clear it.
if command -v idb >/dev/null; then
  stray=$(idb ui describe-all --udid "$UDID" 2>/dev/null | python3 -I -c '
import json, sys
print(" | ".join(e.get("AXLabel") or "" for e in json.load(sys.stdin) if e.get("type") == "StaticText"))' 2>/dev/null || true)
  [ -n "$stray" ] && echo "agent steps e2e: warning: a system alert is up on the simulator ($stray); reboot it if the alert check fails"
fi
xcrun simctl launch "$UDID" "$BUNDLE" -agent-steps-e2e >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/shot-driving" ] || [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/shot-driving" ] && xcrun simctl io "$UDID" screenshot "$SHOTS/agent-steps-e2e-driving.png" >/dev/null 2>&1
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "agent steps e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl io "$UDID" screenshot "$SHOTS/agent-steps-e2e-feed.png" >/dev/null 2>&1
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 -I - "$OUT" <<'PY'
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-steps-e2e.json")))
e = r["evidence"]
print(f'device={r["device"]} os={r["osVersion"]} outcome={r["outcome"]}')
for name in ("launch", "flow", "form", "hang"):
    call = e.get(name)
    print(f"--- {name}: " + ("no result" if call is None else f'{call["images"]} images'))
    if call: print(call["text"])
print("feed step counts:", e["feedStepCounts"], "| banner steps:", e["drivingSteps"], "| unblocked samples:", e["drivingUnblockedSamples"])
if r["pass"]:
    print("AGENT STEPS E2E PASS")
else:
    print("AGENT STEPS E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
