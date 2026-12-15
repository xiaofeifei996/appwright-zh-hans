#!/usr/bin/env bash
# Gate 0 on the simulator: launch the installed app with -gate0 10 -target <ios|sim>, poll for
# DONE, copy the gate0 dir to work/dist/sim-runs/gate0/, print the verdict and a per-run table.
#
# usage: sim-gate0.sh [ios|sim] [runs]   (expects the app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TARGET=${1:-ios}
RUNS=${2:-10}
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/gate0"
POLL_SECONDS=2
MAX_POLLS=900

runs="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents/runs"
count_gate0() { (ls -d "$runs"/gate0-* 2>/dev/null || true) | wc -l | tr -d " "; }
before=$(count_gate0)
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
xcrun simctl launch "$UDID" "$BUNDLE" -gate0 "$RUNS" -target "$TARGET" >/dev/null

dir=""
for _ in $(seq $MAX_POLLS); do
  if [ "$(count_gate0)" -gt "$before" ]; then
    dir=$(ls -d "$runs"/gate0-* | sort | tail -1)
    [ -f "$dir/DONE" ] && break
  fi
  sleep $POLL_SECONDS
done
if [ -z "$dir" ] || [ ! -f "$dir/DONE" ]; then
  echo "gate0: no DONE (crash/timeout)"
  [ -n "$dir" ] && { echo "completed runs:"; wc -l < "$dir/gate0.jsonl"; cat "$dir/gate0.jsonl"; }
  exit 1
fi
rm -rf "$OUT"; mkdir -p "$OUT"; cp -R "$dir"/. "$OUT"/
for g in "$runs"/g0run-*; do [ -d "$g" ] && cp -R "$g" "$OUT/$(basename "$g")"; done 2>/dev/null || true

python3 - "$OUT/gate0.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
mb = lambda b: (b or 0) // 1048576
runs = r["runs"]
base = next((x["footprintAfterBytes"] for x in runs if x["index"] == 2), None)
print(f'target={r["target"]} device={r["device"]} os={r["osVersion"]} runs={len(runs)}/{r["requestedRuns"]}')
print("run rc(fe/ld) fe_ms ld_ms fe_pk ld_pk canRunAgain out o footprint Δrun2")
for x in runs:
    d = "-" if base is None or x["index"] < 2 else f'{mb(x["footprintAfterBytes"]) - mb(base):+d}MB'
    print(f'{x["index"]:>3} {x["frontendRC"]}/{x["linkRC"]} {x["frontendMs"]:.0f} {x["linkMs"] or 0:.0f} '
          f'{mb(x["frontendPeakBytes"])}MB {mb(x["linkPeakBytes"])}MB {int(x["canRunAgain"])} '
          f'{(x["outSHA256"] or "-")[:8]} {(x["objectSHA256"] or "-")[:8]} {mb(x["footprintAfterBytes"])}MB {d}')
print("hashes equal (out):", len({x["outSHA256"] for x in runs}) == 1, "| (out.o):", len({x["objectSHA256"] for x in runs}) == 1)
if r.get("nondeterminismNote"): print("note:", r["nondeterminismNote"])
print("GATE0 PASS" if r["pass"] else "GATE0 FAIL: " + "; ".join(r["reasons"]))
sys.exit(0 if r["pass"] else 2)
PY
