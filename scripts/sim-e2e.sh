#!/usr/bin/env bash
# Stage 3 step 8: launch the installed Debug app with -e2e, which drives the real edit→run loop
# (template build, deliberate type error, fix, 5 text edits, a crashed guest and one more build) through the editor +
# build models, one process; each good build launches the stub guest through GuestLauncher. Screenshots the error state and the final state, copies results to
# work/dist/sim-runs/e2e/, prints a per-build table and the verdict.
#
# usage: sim-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/e2e"
SHOTS="$ROOT/work/dist/screens"
HOLD_SECONDS=6
POLL_SECONDS=1
MAX_POLLS=900

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
mkdir -p "$SHOTS"
xcrun simctl launch "$UDID" "$BUNDLE" -e2e -e2e-hold "$HOLD_SECONDS" >/dev/null

shot() {  # shot <marker> <name>: wait for the marker, capture while the app holds
  for _ in $(seq $MAX_POLLS); do
    [ -f "$e2e/$1" ] && { xcrun simctl io "$UDID" screenshot "$SHOTS/stage3-e2e-$2.png" >/dev/null 2>&1; return 0; }
    sleep $POLL_SECONDS
  done
  echo "e2e: marker $1 never appeared (crash/timeout)"; return 1
}
# Stage 6 captures (guest with its floating capsule, the crash banner) in light and dark, within one hold.
shot6() {  # shot6 <marker> <name>
  for _ in $(seq $MAX_POLLS); do
    if [ -f "$e2e/$1" ]; then
      for mode in light dark; do
        xcrun simctl ui "$UDID" appearance "$mode" >/dev/null 2>&1; sleep 1.2
        xcrun simctl io "$UDID" screenshot "$SHOTS/stage6-$2-$mode.png" >/dev/null 2>&1
      done
      xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1
      return 0
    fi
    sleep $POLL_SECONDS
  done
  echo "e2e: marker $1 never appeared (crash/timeout)"; return 1
}
xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
shot6 shot-guest guest || exit 1
shot shot-error error || exit 1
shot6 shot-crash crash || exit 1
shot shot-final final || exit 1
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "e2e: no DONE (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"

python3 - "$OUT" <<'PY'
import json, os, shutil, sys
out = sys.argv[1]
r = json.load(open(os.path.join(out, "e2e.json")))
mb = lambda b: "-" if b is None else f"{b/1048576:.0f}"
print(f'device={r["device"]} os={r["osVersion"]} builds in process={r["buildsInProcess"]}')
print(f'{"#":>2} {"name":9} {"status":13} {"fe":>6} {"ld":>6} {"pkg":>6} {"run":>6}  fp_before fp_after(MB)  guest launch')
base = None
for i, b in enumerate(r["builds"], 1):
    ph = {p["phase"]: p["milliseconds"] for p in b["phases"]}
    cell = lambda k: f'{ph[k]:.0f}' if k in ph else "-"
    print(f'{i:>2} {b["name"]:9} {b["status"]:13} {cell("frontend"):>6} {cell("link"):>6} {cell("package"):>6} {cell("launch"):>6}  '
          f'{mb(b.get("footprintBeforeBytes")):>9} {mb(b.get("footprintAfterBytes")):>9}      {"yes" if b["hasGuest"] else "no ":3}   {b.get("launchOutcome") or "none"}/{b["launchStatus"]}')
    for d in b["diagnostics"]:
        if d["severity"] == "error": print(f'     error {d.get("file")}:{d["line"]}:{d["column"]} {d["message"]}')
    if b.get("runDirectory") and os.path.isdir(b["runDirectory"]):
        shutil.copytree(b["runDirectory"], os.path.join(out, f'{i:02d}-{b["name"]}-run'), dirs_exist_ok=True)
c = r.get("crash") or {}
print(f'launches recorded: {r["launchCount"]}  launchRecorded: {r["launchCount"] > 0}  crashRecorded: {c.get("recordedOutcome") == "crashed"}  exit info: {c.get("hasLastExit")}')
sh = r.get("sheet") or {}
print(f'sheet open: cover on screen after launch: {sh.get("coverOnScreenAfterLaunch")}  after Show app: {sh.get("coverOnScreenAfterShowApp")}')
print("E2E PASS" if r["pass"] else "E2E FAIL: " + "; ".join(r["reasons"]))
sys.exit(0 if r["pass"] else 2)
PY
