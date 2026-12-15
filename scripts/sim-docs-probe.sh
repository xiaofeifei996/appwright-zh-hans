#!/usr/bin/env bash
# Design guidance: launch the installed Debug app with -docs-probe, which makes real keyless GETs to
# developer.apple.com (SwiftUI Button, the HIG Buttons page, then Button again from the cache) through the app's own
# fetcher, DocC converter and cache. No Claude call and no key. Copies docs-probe.json (sizes and titles only) to
# work/dist/sim-runs/docs-probe/ and prints one line per lookup and the verdict. Needs network on the host.
#
# usage: sim-docs-probe.sh   (expects the Debug app installed on work/sim-udid; run under `heavy` if rebuilding first)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/docs-probe"
POLL_SECONDS=1
MAX_POLLS=90

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
result="$data/Documents/docs-probe.json"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -f "$result"
xcrun simctl launch "$UDID" "$BUNDLE" -docs-probe >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$result" ] && break
  sleep $POLL_SECONDS
done
[ -f "$result" ] || { echo "docs probe: docs-probe.json never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp "$result" "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 - "$OUT/docs-probe.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
for e in r["entries"]:
    print(f'{e["path"]}: bytes={e["bytes"]} title="{e["title"]}" hasAbstract={"yes" if e["hasAbstract"] else "no"} cacheHit={"yes" if e["cacheHit"] else "no"}')
if r["pass"]:
    print("DOCS PROBE PASS")
else:
    print("DOCS PROBE FAIL: " + "; ".join(r["reasons"]))
    sys.exit(2)
PY
