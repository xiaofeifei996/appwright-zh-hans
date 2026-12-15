#!/usr/bin/env bash
# More-frameworks e2e: launch the installed Debug app with -frameworks-e2e, which builds one-file guests for
# AVFoundation, AVKit, Vision, CoreML, MapKit, PhotosUI, Speech, CoreLocation, Charts, Contacts, EventKit, WebKit,
# SpriteKit, SceneKit, NaturalLanguage, CoreHaptics and UserNotifications (plus the bundled fwprobe guest,
# Start not pressed) through the real BuildService, launches each in the stub runtime and watches it.
# The first build runs with an empty module cache (cold), then AVFoundation is rebuilt (warm).
# No network, no key, no permission prompts. Results are copied to work/dist/sim-runs/frameworks-e2e/.
#
# usage: sim-frameworks-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/frameworks-e2e"
POLL_SECONDS=1
MAX_POLLS=1500

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/frameworks-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
xcrun simctl launch "$UDID" "$BUNDLE" -frameworks-e2e >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "frameworks e2e: DONE never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"

python3 - "$OUT" <<'PY'
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "frameworks-e2e.json")))
print(f'runtime={r["runtime"]} cold build={r.get("coldBuildMs")} ms warm build={r.get("warmBuildMs")} ms')
for c in r["cases"]:
    status = "ok" if c["healthy"] else "FAIL"
    print(f'{status:5} {c["name"]:15} {c["phase"]:24} build={c["buildStatus"]} {c["buildMs"]:>6} ms launch={c["launchOutcome"]} end={c["watchEnd"]}')
    for e in c["errors"]: print("      ", e)
if r["pass"]:
    print("FRAMEWORKS E2E PASS")
else:
    print("FRAMEWORKS E2E FAIL"); sys.exit(2)
PY
