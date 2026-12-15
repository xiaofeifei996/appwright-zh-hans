#!/usr/bin/env bash
# Compile + link one sample for an iOS target with an explicit, minimal
# frontend argv and a direct linker call; record time/peak RSS, deps, trace.
#
# usage: dryrun.sh <ios|sim> <sample under samples/> <outdir> [cold|warm]
# env overrides (defaults = Xcode toolchain + full SDK):
#   FRONTEND   swift-frontend binary
#   LINKER     ld64 / ld64.lld binary
#   SDKDIR     SDK root (or slice root)
#   RESDIR     -resource-dir
#   CLANG_RT   libclang_rt.{ios,iossim}.a (or RTDIR: dir holding both)
#   CACHE      module cache dir (default <outdir>/cache)
#   EXTRA_FE   extra frontend args, space-separated (e.g. -plugin-path <dir>)
set -euo pipefail

TARGET_KIND=${1:?ios|sim}
SAMPLE=${2:?hello|app|macros}
OUT=${3:?outdir}
CACHE_MODE=${4:-cold}

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/samples/$SAMPLE.swift"
DEV=$(xcode-select -p)
TC="$DEV/Toolchains/XcodeDefault.xctoolchain/usr"
MIN_OS=17.0
SDK_VER=${SDK_VER:-27.2}

case "$TARGET_KIND" in
  ios) TRIPLE=arm64-apple-ios$MIN_OS; SDKNAME=iphoneos; PLAT=ios; RT=ios ;;
  sim) TRIPLE=arm64-apple-ios$MIN_OS-simulator; SDKNAME=iphonesimulator; PLAT=ios-simulator; RT=iossim ;;
  *) echo "bad target $TARGET_KIND" >&2; exit 2 ;;
esac

FRONTEND=${FRONTEND:-$(xcrun -f swift-frontend)}
LINKER=${LINKER:-$(xcrun -f ld)}
SDKDIR=${SDKDIR:-$(xcrun --show-sdk-path --sdk $SDKNAME)}
RESDIR=${RESDIR:-$TC/lib/swift}
CLANG_RT=${CLANG_RT:-${RTDIR:-$TC/lib/clang/21/lib/darwin}/libclang_rt.$RT.a}
CACHE=${CACHE:-$OUT/cache}

mkdir -p "$OUT"
[ "$CACHE_MODE" = cold ] && rm -rf "$CACHE"
mkdir -p "$CACHE"

EXTRA=()
[ "$SAMPLE" != hello ] && EXTRA+=(-parse-as-library)
# The macros sample expands Apple macros: the platform's host plugins provide them
# (the slice-closure run loads them from the same place; on device they are in-process).
if [ "$SAMPLE" = macros ] && [ -z "${PLUGIN_PATH_SET:-}" ]; then
  # Both targets use the iPhoneOS platform's plugins; the simulator platform dir lacks some.
  EXTRA+=(-plugin-path "$DEV/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins")
fi
# shellcheck disable=SC2206
[ -n "${EXTRA_FE:-}" ] && EXTRA+=($EXTRA_FE)

FE_ARGS=(-frontend -c -primary-file "$SRC"
  -target "$TRIPLE" -sdk "$SDKDIR" -resource-dir "$RESDIR"
  -module-name "$SAMPLE" -Onone -swift-version 5
  -module-cache-path "$CACHE" -enable-cross-import-overlays
  -emit-dependencies-path "$OUT/$SAMPLE.d"
  -emit-loaded-module-trace-path "$OUT/$SAMPLE.trace.json"
  "${EXTRA[@]}" -o "$OUT/$SAMPLE.o")

LD_ARGS=(-arch arm64 -platform_version "$PLAT" "$MIN_OS" "$SDK_VER"
  -syslibroot "$SDKDIR" -L"$SDKDIR/usr/lib/swift" -rpath /usr/lib/swift
  "$OUT/$SAMPLE.o" -lSystem "$CLANG_RT" -o "$OUT/$SAMPLE")
[ "$TARGET_KIND" = sim ] && LD_ARGS+=(-adhoc_codesign)
# lld defaults to classic dyld info; Apple's ld uses chained fixups for iOS 17.
case "$(basename "$LINKER")" in *lld*) LD_ARGS+=(-fixup_chains) ;; esac

printf '%q ' "$FRONTEND" "${FE_ARGS[@]}" > "$OUT/frontend.cmd"; echo >> "$OUT/frontend.cmd"
printf '%q ' "$LINKER" "${LD_ARGS[@]}" > "$OUT/link.cmd"; echo >> "$OUT/link.cmd"

ms() { python3 -c 'import time; print(int(time.time()*1000))'; }

t0=$(ms)
/usr/bin/time -l "$FRONTEND" "${FE_ARGS[@]}" 2> "$OUT/frontend.err" || { cat "$OUT/frontend.err" >&2; exit 1; }
t1=$(ms)
/usr/bin/time -l "$LINKER" "${LD_ARGS[@]}" -t > "$OUT/link.trace" 2> "$OUT/link.err" || { cat "$OUT/link.err" >&2; exit 1; }
t2=$(ms)

rss() { awk '/maximum resident set size/{print $1}' "$1"; }
fp()  { awk '/peak memory footprint/{print $1}' "$1"; }
cache_kb=$(du -sk "$CACHE" | cut -f1)

cat > "$OUT/metrics.json" <<EOF
{"target":"$TARGET_KIND","sample":"$SAMPLE","cache":"$CACHE_MODE",
 "frontend_ms":$((t1-t0)),"link_ms":$((t2-t1)),
 "frontend_maxrss_bytes":$(rss "$OUT/frontend.err"),"frontend_peak_footprint_bytes":$(fp "$OUT/frontend.err"),
 "link_maxrss_bytes":$(rss "$OUT/link.err"),"link_peak_footprint_bytes":$(fp "$OUT/link.err"),
 "module_cache_kb":$cache_kb}
EOF
file "$OUT/$SAMPLE" > "$OUT/file.txt"
otool -hl "$OUT/$SAMPLE" > "$OUT/otool-hl.txt"
otool -L "$OUT/$SAMPLE" > "$OUT/otool-L.txt"
nm -u "$OUT/$SAMPLE" | sort > "$OUT/nm-u.txt"
cat "$OUT/metrics.json"
