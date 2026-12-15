#!/usr/bin/env bash
# Apps home screen e2e: launch the installed Debug app with -home-e2e, which builds two projects, launches and switches
# between them from the Apps tab, checks launch-path parity, deletes an app during its launch and a project with its
# install (HomeE2E.swift). Screenshots the switched and final states, copies results to work/dist/sim-runs/home-e2e/,
# prints the checks and the verdict.
#
# usage: sim-home-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/home-e2e"
SHOTS="$ROOT/work/dist/screens"
HOLD_SECONDS=4
POLL_SECONDS=1
MAX_POLLS=900

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/home-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
mkdir -p "$SHOTS"
xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
xcrun simctl launch "$UDID" "$BUNDLE" -home-e2e -home-e2e-hold "$HOLD_SECONDS" >/dev/null

shot() {  # shot <marker> <name>: wait for the marker, capture while the app holds
  for _ in $(seq $MAX_POLLS); do
    if [ -f "$e2e/$1" ]; then
      for mode in light dark; do
        xcrun simctl ui "$UDID" appearance "$mode" >/dev/null 2>&1; sleep 1
        xcrun simctl io "$UDID" screenshot "$SHOTS/home-e2e-$2-$mode.png" >/dev/null 2>&1
      done
      xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1
      return 0
    fi
    sleep $POLL_SECONDS
  done
  echo "home-e2e: marker $1 never appeared (crash/timeout)"; return 1
}
shot shot-switched switched || exit 1
shot shot-final final || exit 1
for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "home-e2e: no DONE (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"
# Home run folders are written next to the build runs, not under home-e2e/: keep the two newest as evidence.
ls -1d "$data"/Documents/runs/*-home 2>/dev/null | tail -4 | while read -r d; do cp -R "$d" "$OUT/$(basename "$d")"; done

python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
r = json.load(open(os.path.join(out, "home-e2e.json")))
o = r["observations"]
yn = lambda b: "yes" if b else "NO"
print(f'device={r["device"]} os={r["osVersion"]}')
print(f'builds launched via Build & Run: {yn(o["buildsLaunched"])}')
s = o["switchedLaunch"]
print(f'home launch: {s["outcome"]} source={s["source"]} tapToFirstScene={s.get("tapToFirstSceneMs")} ms  build section: {s["hasBuildSection"]}')
print(f'first app after switch: {o.get("replacedOutcome")}  live guests: {o["liveGuestsAfterSwitch"]}  tile order: {o["catalogOrder"]}')
for k, label in (("removeApp", "remove app"), ("deleteProject", "delete project")):
    x = o[k]; print(f'{label}: existed before (bundle {yn(x["bundleExistedBefore"])}, data {yn(x["dataExistedBefore"])}); '
                    f'tile gone {yn(x["tileGone"])}, bundle gone {yn(x["bundleGone"])}, data gone {yn(x["dataGone"])}')
for c in o["parity"]:
    print(f'parity {c["name"]}: build={c.get("build")} home={c.get("home")}')
d = o["deleteDuringLaunch"]
print(f'delete during launch: refused {yn(d["refusedWithLaunchInProgress"])}, bundle intact {yn(d["bundleIntactWhileHeld"])}, '
      f'launch completed {yn(d["launchCompleted"])}, removed after {yn(d["removedAfterRelease"])}')
w = o["deleteWhileExiting"]
print(f'launch during a removal\'s exit wait: launch {w["launchOutcome"]} (failed as being deleted: {yn(w["launchFailedAsBeingDeleted"])}), '
      f'removal refused: {yn(w["removalRefused"])}, bundle intact: {yn(w["bundleIntact"])}, live guests: {w["liveGuestsAfter"]}')
print("  outcome: " + ("removal refused → launch ran, bundle kept" if w["removalRefused"] else
      "launch failed as being deleted → removal completed, bundle gone" if w["launchFailedAsBeingDeleted"] else
      "neither refused nor failed as being deleted (see verdict)"))
print(f'refused project delete kept the project: {yn(d["projectKeptWhenRefused"])}  project gone after a delete: {yn(o["projectGoneAfterDelete"])}')
print(f'pre-record log line kept: {yn(o["preLaunchLogHasPreflightLine"])}')
print("HOME E2E PASS" if r["pass"] else "HOME E2E FAIL: " + "; ".join(r["reasons"]))
sys.exit(0 if r["pass"] else 2)
PY
