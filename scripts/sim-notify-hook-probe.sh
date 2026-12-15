#!/usr/bin/env bash
# P-12 guest notification hook probe: launch the installed Debug app with -notify-hook-probe (NotifyHookProbe.swift). It
# installs the shipping hook (host/GuestNotify) in a throwaway app process on a scratch capture folder that a probe
# responder answers like the host, calls every hooked UNUserNotificationCenter API in completion and async form, the
# unsupported cases, one unanswered call (200 ms) and the unhooked calls on the stand-in center, writes
# notify-hook-probe.json and exits. This script checks every request the hook wrote against the wire-format fixtures (same op, no keys the fixture lacks) and prints the verdict.
# Copies the result to work/dist/sim-runs/notify-hook-probe/. No network and no key.
#
# usage: sim-notify-hook-probe.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/notify-hook-probe"
FIXTURES="$ROOT/host/EditRunKit/Tests/EditRunKitTests/Fixtures/GuestNotify"
POLL_SECONDS=1
MAX_POLLS=90

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
result="$data/Documents/notify-hook-probe.json"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -f "$result"
xcrun simctl launch "$UDID" "$BUNDLE" -notify-hook-probe >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$result" ] && break
  sleep $POLL_SECONDS
done
[ -f "$result" ] || { echo "notify hook probe: notify-hook-probe.json never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp "$result" "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 -I - "$OUT/notify-hook-probe.json" "$FIXTURES" <<'PY'
import json, os, sys
r = json.load(open(sys.argv[1]))
fixtures = {name[:-5]: json.load(open(os.path.join(sys.argv[2], name))) for name in os.listdir(sys.argv[2]) if name.endswith(".json")}
for c in r["calls"]:
    print(f'{c["name"]}: {c["outcome"]}')
for line in r["unsupportedErrors"]:
    print("unsupported:", line)
print(f'unanswered: settings={r["timeoutSettings"]} authorize={r["timeoutAuthorized"]} addFailed={r["timeoutAddFailed"]}')
print("process center pending:", r["originalPendingCount"])
for c in r.get("standInCalls", []):
    print(f'stand-in {c["name"]}: {c["outcome"]}')
reasons = list(r["reasons"])
# Each request matches its fixture's op and carries no key the fixture (or the wire format's optional fields) lacks.
optional = {"subtitle", "sound", "badge"}
for text in r["requests"]:
    req = json.loads(text)
    op = req.get("op")
    name = {"add": "add-calendar" if "calendar" in req.get("trigger", {}) else "add-interval"}.get(op, op)
    fixture = fixtures.get(name)
    if fixture is None:
        reasons.append(f"request op {op} has no fixture"); continue
    allowed = set(fixture) if op != "add" else set(fixtures["add-interval"]) | set(fixtures["add-calendar"])
    extra = set(req) - allowed - optional
    if extra: reasons.append(f"{name} request has keys the fixture lacks: {sorted(extra)}")
    if set(req.get("trigger", {})) - set(fixture.get("trigger", {})):
        reasons.append(f"{name} trigger keys differ from the fixture")
print("requests checked against fixtures:", len(r["requests"]))
if r["pass"] and not reasons:
    print("NOTIFY HOOK PROBE PASS")
else:
    print("NOTIFY HOOK PROBE FAIL: " + "; ".join(reasons))
    sys.exit(2)
PY
