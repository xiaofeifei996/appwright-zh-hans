#!/usr/bin/env bash
# Reproducible SDK-slice producer: trace every sample for both targets, build
# one slice per SDK, report sizes, then prove the slice alone is closed
# (compile + link every sample against it, and check autolink entries resolve).
#
# usage: build-slice.sh [--samples "hello app macros ..."] [--out <dir>] [--no-closure]
#   --samples   override the sample list (default: SAMPLES below)
#   --out       slice output root (default work/dist/slice)
#   --no-closure  skip the closure + autolink checks
#   --closure-only  skip tracing and slicing; re-run the closure + autolink checks on an existing slice
# env: EXTRA_SWIFT_FLAGS passes through to dryrun.sh (e.g. "-D OMIT_VISION")
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

SAMPLES="hello app macros crossimports frameworks fwprobe"
OUT="$ROOT/work/dist/slice"
CLOSURE=1
CLOSURE_ONLY=0
TRACE_ROOT="$ROOT/work/trace"
while [ $# -gt 0 ]; do
  case "$1" in
    --samples) SAMPLES=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --no-closure) CLOSURE=0; shift ;;
    --closure-only) CLOSURE_ONLY=1; shift ;;
    --trace-root) TRACE_ROOT=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done

SDK_FOR_ios=iphoneos; SDK_FOR_sim=iphonesimulator
BASELINE="$ROOT/notes/dryrun/slice-sizes.json"

if [ "$CLOSURE_ONLY" = 0 ]; then
echo "== trace: $SAMPLES"
rm -rf "$TRACE_ROOT"
for t in ios sim; do
  for s in $SAMPLES; do
    "$ROOT/scripts/dryrun.sh" $t "$s" "$TRACE_ROOT/$t-$s" cold | tr -d '\n'; echo
  done
done

for t in ios sim; do
  var=SDK_FOR_$t; sdk=${!var}
  runs=(); for s in $SAMPLES; do runs+=("$TRACE_ROOT/$t-$s"); done
  echo "== slice $sdk"
  python3 "$ROOT/scripts/make-sdk-slice.py" "$(xcrun --show-sdk-path --sdk $sdk)" "$OUT/$sdk" "${runs[@]}"
done

echo "== sizes"
for sdk in iphoneos iphonesimulator; do
  python3 "$ROOT/scripts/slice-sizes.py" "$OUT/$sdk" $( [ -f "$BASELINE" ] && echo --baseline "$BASELINE" ) \
    --json "$OUT/$sdk.sizes.json" --top 12
done
fi

[ "$CLOSURE" = 1 ] || exit 0
echo "== closure: compile+link every sample against the slice alone"
for t in ios sim; do
  var=SDK_FOR_$t; sdk=${!var}
  for s in $SAMPLES; do
    d="$TRACE_ROOT/closure-$t-$s"
    SDKDIR="$OUT/$sdk" RESDIR="$ROOT/work/dist/resource-dir" RTDIR="$ROOT/work/dist/resource-dir" \
      "$ROOT/scripts/dryrun.sh" $t "$s" "$d" cold > /dev/null \
      || { echo "CLOSURE FAIL: $t $s" >&2; exit 1; }
    echo "closure ok: $t $s"
    python3 "$ROOT/scripts/check-autolink.py" "$OUT/$sdk" "$d/$s.o" \
      || { echo "AUTOLINK FAIL: $t $s" >&2; exit 1; }
  done
done
echo "== overlay pairs: import both halves of every cross-import pair left in the slice"
for t in ios sim; do
  var=SDK_FOR_$t; sdk=${!var}
  python3 "$ROOT/scripts/check-overlay-pairs.py" "$OUT/$sdk" $t || { echo "OVERLAY PAIRS FAIL: $t" >&2; exit 1; }
done
echo "SLICE OK"
