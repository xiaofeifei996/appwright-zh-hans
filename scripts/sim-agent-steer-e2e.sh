#!/usr/bin/env bash
# Steering a running request: launch the installed Debug app with -agent-steer-e2e (AgentSteerE2E.swift). One chat with a
# ScriptedBackend, the real tools and the real BuildService. Request 1 gets three added messages during its first turn
# (one is taken back): the first tool round delivers the other two, in order, after its results, and the log gets a
# "You added" entry. A fourth message added during the final turn is sent as request 2 on its own. Request 3 is cancelled
# with a message queued: the text comes back as the composer's draft. Copies results to
# work/dist/sim-runs/agent-steer-e2e/ and prints the verdict. No network and no key.
#
# usage: sim-agent-steer-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/agent-steer-e2e"
POLL_SECONDS=1
MAX_POLLS=600

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/agent-steer-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
xcrun simctl launch "$UDID" "$BUNDLE" -agent-steer-e2e >/dev/null
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "agent steer e2e: DONE never appeared (crash/timeout)"; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"

python3 -I - "$OUT" <<'PY'
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "agent-steer-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]} backend requests={r["backendRequests"]} outcomes={r["outcomes"]}')
print("requests:", " | ".join(r["prompts"]))
if r["pass"]:
    print("AGENT STEER E2E PASS")
else:
    print("AGENT STEER E2E FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
