#!/usr/bin/env bash
# Launches the installed Debug app with -template-e2e, which creates every starter template (blank, list, timer, game),
# builds each with the real compiler and launches it on the stub guest. Copies results to work/dist/sim-runs/template-e2e/
# and prints one line per template and the verdict. Exits non-zero unless all pass.
# No network and no key.
#
# usage: sim-template-e2e.sh [swift6|release]   (expects the Debug app installed on work/sim-udid)
# With swift6 or release, every template is built with those build settings (Swift 6 plus a custom flag, or -O) and the
# results go to work/dist/sim-runs/template-e2e-<mode>/; build-log.txt there shows the target triple and settings.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
MODE=${1:-}
OUT="$ROOT/work/dist/sim-runs/template-e2e${MODE:+-$MODE}"
POLL_SECONDS=1
MAX_POLLS=900

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/template-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
xcrun simctl launch "$UDID" "$BUNDLE" -template-e2e ${MODE:+-template-e2e-settings "$MODE"} >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "template e2e: DONE never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 - "$OUT" <<'PY'
import json, os, subprocess, sys
r = json.load(open(os.path.join(sys.argv[1], "template-e2e.json")))
print(f'device={r["device"]} os={r["osVersion"]}')
for t in r["templates"]:
    print(f'{t["template"]:6} build={"ok" if t["succeeded"] else "FAILED"} guest={"yes" if t["hasGuest"] else "no"} launch={t["launchOutcome"]} files={t["files"]}')
    for e in t["errors"][:3]: print("   error:", e)
for reason in r["reasons"]: print("  -", reason)
# Share Source: each template's zip must list its sources and the sanitized manifest, and nothing private.
bad = 0
for t in r["templates"]:
    zip_path = os.path.join(sys.argv[1], t["template"] + "-source.zip")
    names = subprocess.run(["unzip", "-Z1", zip_path], capture_output=True, text=True).stdout.split("\n") if os.path.exists(zip_path) else []
    folder = names[0] if names else ""
    expected = [folder + n for n in t["files"]] + [folder + "project.json"]
    missing = [n for n in expected if n not in names]
    leaked = [n for n in names if "/agent/" in n or "/Attachments/" in n or "last-launch" in n or "last-build" in n]
    print(f'{t["template"]:6} source zip: {len(names)} entries under {folder!r} missing={missing} leaked={leaked}')
    bad += bool(missing or leaked or not names)
print("TEMPLATE E2E " + ("PASS" if r["pass"] and not bad else "FAIL"))
sys.exit(0 if r["pass"] and not bad else 1)
PY
