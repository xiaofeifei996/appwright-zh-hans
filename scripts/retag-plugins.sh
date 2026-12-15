#!/usr/bin/env bash
# Spike 2a step 2: copy Xcode 27.2's macro plugins + their host dependency closure
# (Apple's libSwiftInProcPluginServer + swift-syntax dylibs), re-tag them for iOS and
# rewrite the few macOS-only load paths, so the app can embed them in Frameworks/.
#
# Per dylib (all binary-level, no code changes; tallied in notes/patch-tally.md):
#   - vtool -set-build-version: MACOS -> IOS (device) / IOSSIMULATOR (sim), minos 17.0
#   - install_name_tool: (Private)Frameworks `Versions/X/` paths -> iOS flat
#     bundle paths; `@rpath/XcodeDefaultTools-*/../libX` -> `@rpath/libX`; -id @rpath/libX;
#     add rpath @loader_path
#   - dylibs importing the macOS-only `_stdlib_isOSVersionAtLeastOrVariantVersionAtLeast`
#     bind libswiftCore through libMacroOSCompat.dylib, which re-exports the OS
#     libswiftCore and adds that one function (host/MacroCompat/MacroOSCompat.c)
#   - ad hoc signed (re-signed with the app later)
#
# usage: retag-plugins.sh ios|sim      -> work/dist/macro-plugins/<ios|sim>/*.dylib
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
KIND=${1:?ios|sim}
XC=$(xcode-select -p)
PLUGINS="$XC/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins"
PLATHOST="$XC/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host"
HOST="$XC/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host"
MINOS=17.0
SDKVER=27.2
VARIANT_SYM='_$ss042_stdlib_isOSVersionAtLeastOrVariantVersiondE0yBi1_Bw_BwBwBwBwBwtF'
case $KIND in
  ios) PLATFORM=ios; SDKNAME=iphoneos; TRIPLE=arm64-apple-ios$MINOS ;;
  sim) PLATFORM=iossim; SDKNAME=iphonesimulator; TRIPLE=arm64-apple-ios$MINOS-simulator ;;
  *) echo "usage: $0 ios|sim" >&2; exit 2 ;;
esac
SDK=$(xcrun --sdk $SDKNAME --show-sdk-path)
OUT="$ROOT/work/dist/macro-plugins/$KIND"
rm -rf "$OUT"; mkdir -p "$OUT"

# 1. Sources: every plugin, the in-proc server, then the @rpath closure of both.
srcs=("$PLUGINS"/*.dylib "$PLATHOST/libAppIntentSchemas.dylib" "$HOST/libSwiftInProcPluginServer.dylib")
for s in "${srcs[@]}"; do cp "$s" "$OUT/"; done
while :; do
  added=0
  for f in "$OUT"/*.dylib; do
    for dep in $(otool -L "$f" | awk 'NR>1 && $1 ~ /^@rpath\//{print $1}'); do
      name=$(basename "$dep")
      [ -f "$OUT/$name" ] && continue
      src=$(ls "$HOST/$name" "$PLATHOST/$name" 2>/dev/null | head -1)
      [ -n "$src" ] || { echo "unresolved $dep (from $(basename "$f"))" >&2; exit 1; }
      cp "$src" "$OUT/"; added=1
    done
  done
  [ $added = 1 ] || break
done
chmod u+w "$OUT"/*.dylib

# 2. Compat shim (re-exports the OS libswiftCore, so there is still one Swift runtime).
xcrun clang -target "$TRIPLE" -isysroot "$SDK" -dynamiclib -O2 \
  -install_name @rpath/libMacroOSCompat.dylib \
  -Wl,-reexport_library,"$SDK/usr/lib/swift/libswiftCore.tbd" \
  -o "$OUT/libMacroOSCompat.dylib" "$ROOT/host/MacroCompat/MacroOSCompat.c"

# 3. Rewrite + re-tag.
for f in "$OUT"/*.dylib; do
  name=$(basename "$f")
  [ "$name" = libMacroOSCompat.dylib ] && continue
  codesign --remove-signature "$f" 2>/dev/null || true
  args=(-id "@rpath/$name")
  while read -r dep; do
    case $dep in
      /System/Library/*Frameworks/*.framework/Versions/*)
        args+=(-change "$dep" "$(sed -E 's|^(.*/([^/]+)\.framework)/Versions/[^/]+/.*$|\1/\2|' <<<"$dep")") ;;
      @rpath/*/../*) args+=(-change "$dep" "@rpath/$(basename "$dep")") ;;
      /Applications/*) ;; # own install name (LC_ID_DYLIB), replaced by -id
    esac
  done < <(otool -L "$f" | awk 'NR>1{print $1}')
  # (capture first: grep -q under pipefail turns the writer's SIGPIPE into "no match")
  fixups=$(dyld_info -fixups "$f")
  if grep -qF "libswiftCore/$VARIANT_SYM" <<<"$fixups"; then
    args+=(-change /usr/lib/swift/libswiftCore.dylib @rpath/libMacroOSCompat.dylib)
    echo "compat: $name"
  fi
  loadcmds=$(otool -l "$f")
  grep -A2 LC_RPATH <<<"$loadcmds" | grep -q 'path @loader_path ' || args+=(-add_rpath @loader_path)
  install_name_tool "${args[@]}" "$f" 2>"$OUT/.int.err" || { cat "$OUT/.int.err" >&2; exit 1; }
  vtool -set-build-version $PLATFORM $MINOS $SDKVER -replace -output "$f.tmp" "$f"
  mv "$f.tmp" "$f"
done

# 4. Sign ad hoc and report.
codesign -f -s - "$OUT"/*.dylib 2>&1 | grep -v 'replacing existing signature' || true
for f in "$OUT"/*.dylib; do
  printf '%-45s %10s  %s\n' "$(basename "$f")" "$(stat -f%z "$f")" \
    "$(vtool -show-build "$f" | awk '/platform|minos/{printf $2" "}')"
done
rm -f "$OUT/.int.err"
du -sh "$OUT"
