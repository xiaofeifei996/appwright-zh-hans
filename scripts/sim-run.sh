#!/usr/bin/env bash
# Step 9: run the host app in the iOS simulator for <samples>x{cold,warm}
# (-target given as $1, default ios), collect each run dir into
# work/dist/sim-runs/<target>-<sample>-<cache>/, and verify the Mach-O against
# the step-1 Xcode reference (work/dry/xcode-fullres/<t>-<sample>).
#
# usage: sim-run.sh [ios|sim] [samples...]   (default samples: hello app;
#        expects the app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TARGET=${1:-ios}
shift || true
SAMPLES=(hello app)
[ $# -gt 0 ] && SAMPLES=("$@")
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs"
POLL_SECONDS=2
MAX_POLLS=600
mkdir -p "$OUT"

data_dir() { xcrun simctl get_app_container "$UDID" "$BUNDLE" data; }

run_one() {
  local sample=$1 cache=$2 name="$TARGET-$1-$2"
  local runs; runs="$(data_dir)/Documents/runs"
  local before; before=$(ls "$runs" 2>/dev/null | wc -l)
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -autorun "$sample" -target "$TARGET" -cache "$cache" >/dev/null
  local dir=""
  for _ in $(seq $MAX_POLLS); do
    if [ "$(ls "$runs" 2>/dev/null | wc -l)" -gt "$before" ]; then
      dir="$runs/$(ls "$runs" | sort | tail -1)"
      [ -f "$dir/DONE" ] && break
    fi
    sleep $POLL_SECONDS
  done
  [ -n "$dir" ] && [ -f "$dir/DONE" ] || { echo "$name: no DONE (crash/timeout)"; [ -n "$dir" ] && tail -5 "$dir/log.txt"; return 1; }
  rm -rf "${OUT:?}/$name"; cp -R "$dir" "$OUT/$name"
  verify "$name" "$sample"
}

verify() {
  local name=$1 sample=$2 d="$OUT/$1" ref="$ROOT/work/dry/xcode-fullres/$TARGET-$2"
  local bin="$d/out"
  [ -f "$bin" ] || { echo "$name: no output"; return 1; }
  file "$bin" > "$d/file.txt"; otool -hl "$bin" > "$d/otool-hl.txt"
  otool -L "$bin" > "$d/otool-L.txt"; nm -u "$bin" | sort > "$d/nm-u.txt"
  local lset nmu bv
  lset=$(diff <(tail -n +2 "$ref/otool-L.txt" | sed 's/ (.*//' | sort) <(tail -n +2 "$d/otool-L.txt" | sed 's/ (.*//' | sort) >/dev/null && echo same || echo DIFF)
  nmu=$( (diff "$ref/nm-u.txt" "$d/nm-u.txt" || true) | (grep '^[<>]' || true) | tr '\n' ' ')
  bv=$(grep -A4 LC_BUILD_VERSION "$d/otool-hl.txt" | awk '/platform|minos|sdk/{printf $2" "}')
  python3 - "$d/result.json" "$name" "$(cut -d: -f2- "$d/file.txt")" "$lset" "${nmu:-none}" "$bv" <<'EOF'
import json, sys
r = json.load(open(sys.argv[1]))
st = {s["name"]: s for s in r["stages"]}
fe, ln = st.get("frontend", {}), st.get("link", {})
mb = lambda b: f"{b/1048576:.0f}MB"
print(f'{sys.argv[2]}: ok={r["succeeded"]} fe={fe.get("milliseconds",0):.0f}ms/{mb(fe.get("peakFootprintBytes",0))} '
      f'ld={ln.get("milliseconds",0):.0f}ms/{mb(ln.get("peakFootprintBytes",0))} ledgerPeak={mb(r["ledgerPeakFootprintBytes"])} '
      f'cache={mb(r["moduleCacheBytes"])} out={r["outputBytes"]}B |{sys.argv[3]}| L:{sys.argv[4]} nm-u extra:{sys.argv[5]} bv:{sys.argv[6]}')
EOF
}

for sample in "${SAMPLES[@]}"; do
  for cache in cold warm; do
    run_one "$sample" "$cache"
  done
done
