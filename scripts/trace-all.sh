#!/usr/bin/env bash
# Run dryrun.sh for {ios,sim}x{hello,app} into <outroot>/<t>-<s>.
# usage: trace-all.sh <outroot> [cold|warm]   (env passes through to dryrun.sh;
# SLICE_ROOT=<dir> selects SDKDIR=<dir>/{iphoneos,iphonesimulator})
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUTROOT=${1:?outroot}; MODE=${2:-cold}
for t in ios sim; do
  sdk=iphoneos; [ $t = sim ] && sdk=iphonesimulator
  for s in hello app; do
    if [ -n "${SLICE_ROOT:-}" ]; then export SDKDIR="$SLICE_ROOT/$sdk"; fi
    "$ROOT/scripts/dryrun.sh" $t $s "$OUTROOT/$t-$s" "$MODE" | tr -d '\n'; echo
  done
done
