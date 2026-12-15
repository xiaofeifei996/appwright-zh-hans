#!/usr/bin/env bash
# Project files: launch the installed Debug app with -assets-probe, which makes ONE real download through the app's own
# downloader, URLSession fetcher and resolver, then tries two local URLs that must be refused before any connection.
#   picture: https://upload.wikimedia.org/wikipedia/commons/7/74/Red_Pencil_Icon.png
#            Wikimedia Commons "Red Pencil Icon.png", 16x16 PNG, 269 bytes, licence CC0 (public domain dedication).
#   refused: https://localhost/x.png and https://127.0.0.1/x.png
# The User-Agent is "Appwright/1 (+https://github.com/blackpaw-studio/appwright)"; if Wikimedia answers 403, revisit it. No Claude call and
# no key. Copies assets-probe.json to work/dist/sim-runs/assets-probe/ and prints one line per attempt and the verdict.
# Needs network on the host.
#
# usage: sim-assets-probe.sh   (expects the Debug app installed on work/sim-udid; run under `heavy` if rebuilding first)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/assets-probe"
POLL_SECONDS=1
MAX_POLLS=90

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
result="$data/Documents/assets-probe.json"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -f "$result"
xcrun simctl launch "$UDID" "$BUNDLE" -assets-probe >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$result" ] && break
  sleep $POLL_SECONDS
done
[ -f "$result" ] || { echo "assets probe: assets-probe.json never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp "$result" "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 - "$OUT/assets-probe.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
for e in r["entries"]:
    outcome = f'downloaded bytes={e["bytes"]}' if e["downloaded"] else f'refused ({e.get("detail")})'
    print(f'{e["url"]}: {outcome} connections={e["connections"]} elapsed={e["elapsedMilliseconds"]}ms')
if r["pass"]:
    print("ASSETS PROBE PASS")
else:
    print("ASSETS PROBE FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
