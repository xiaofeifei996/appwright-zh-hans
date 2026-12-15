#!/usr/bin/env bash
# Run link e2e: appwright://run/<id> handed to the app at cold start (DEBUG -open-run-link, because simctl openurl raises
# a system "Open in Appwright?" prompt a script can't tap) for the three outcomes:
#   installed  -> launches the installed build (a new *-home run record appears)
#   needs build-> opens the project with "Build this app first." (no launch)
#   unknown    -> Apps home with "That app no longer exists." (no launch)
# Writes work/dist/screens/hs-run-{installed,needs-build,unknown}.png and prints PASS/FAIL per case.
#
# usage: sim-run-link-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
SHOTS="$ROOT/work/dist/screens"
SETTLE=8
NOTICE_SETTLE=4   # the notice clears itself after 6 s, so capture it early
mkdir -p "$SHOTS"
data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
runs="$data/Documents/UIDemo/runs"
failed=0

cleanup() {
  xcrun simctl ui "$UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

launch() {  # launch <scene> [url] [settle seconds]
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  if [ -n "${2:-}" ]; then
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" -open-run-link "$2" >/dev/null
  else
    xcrun simctl launch "$UDID" "$BUNDLE" -ui-demo "$1" >/dev/null
  fi
  sleep "${3:-$SETTLE}"
}

id_of() {  # id_of <project name>: demo project IDs are stable across launches
  python3 - "$data/Documents/UIDemo/Projects" "$1" <<'PY'
import glob, json, os, sys
for f in glob.glob(os.path.join(sys.argv[1], "*", "project.json")):
    p = json.load(open(f))
    if p["name"] == sys.argv[2]: print(p["id"])
PY
}

home_runs() { ls -1d "$runs"/*-home 2>/dev/null | wc -l | tr -d ' '; }

check() {  # check <label> <expected new home runs> <before>
  local after; after=$(home_runs)
  if [ "$((after - $3))" -eq "$2" ]; then echo "PASS $1 (new home launches: $2)"; else echo "FAIL $1: expected $2 new home launches, saw $((after - $3))"; failed=1; fi
}

xcrun simctl ui "$UDID" appearance light >/dev/null
launch apps-grid
counter=$(id_of Counter)
launch apps-empty
buildless=$(id_of Counter)
[ -n "$counter" ] && [ -n "$buildless" ] || { echo "FAIL: demo project IDs not found"; exit 1; }

xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$runs"   # so a Counter record can only come from this link
launch apps-grid "appwright://run/$counter"
xcrun simctl io "$UDID" screenshot "$SHOTS/hs-run-installed.png" >/dev/null 2>&1
# apps-grid launches Weather Card itself; the link adds a Counter launch (DemoApp1) on top.
ls -1d "$runs"/*-DemoApp1-home >/dev/null 2>&1 && echo "PASS installed (Counter launched from the link)" || { echo "FAIL installed: no Counter home launch"; failed=1; }

launch apps-empty
before=$(home_runs)
launch apps-empty "appwright://run/$buildless" "$NOTICE_SETTLE"
xcrun simctl io "$UDID" screenshot "$SHOTS/hs-run-needs-build.png" >/dev/null 2>&1
check "needs build (no launch)" 0 "$before"

launch apps-empty "appwright://run/$(uuidgen)" "$NOTICE_SETTLE"
xcrun simctl io "$UDID" screenshot "$SHOTS/hs-run-unknown.png" >/dev/null 2>&1
check "unknown (no launch)" 0 "$before"
exit $failed
