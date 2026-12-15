#!/usr/bin/env bash
# Assemble work/dist/resource-dir, the clang resource directory bundle-resources.sh copies into the app:
#   clang/include         clang's builtin headers from the iOS LLVM build (build-ios.sh ios llvm)
#   libclang_rt.ios.a     the compiler runtime for device and simulator, taken from Xcode's toolchain, thinned to arm64
#   libclang_rt.iossim.a
#
# usage: make-resource-dir.sh
# env: OUT (default work/dist/resource-dir), LLVM_BUILD (default work/build/ios/llvm)
# Warning: OUT is deleted (rm -rf) and recreated on every run, so point it only at a directory this script owns.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-"$ROOT/work/dist/resource-dir"}
LLVM_BUILD=${LLVM_BUILD:-"$ROOT/work/build/ios/llvm"}
TC="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr"

# The headers sit under lib/clang/<major>/include; Xcode's runtime under the same <major>.
HEADERS=$(ls -d "$LLVM_BUILD"/lib/clang/*/include 2>/dev/null | head -1)
[ -n "$HEADERS" ] || { echo "no clang headers in $LLVM_BUILD (run scripts/build-ios.sh ios llvm)" >&2; exit 1; }
MAJOR=$(basename "$(dirname "$HEADERS")")
RT="$TC/lib/clang/$MAJOR/lib/darwin"
for lib in libclang_rt.ios.a libclang_rt.iossim.a; do
  [ -f "$RT/$lib" ] || { echo "missing $RT/$lib" >&2; exit 1; }
done

rm -rf "$OUT"; mkdir -p "$OUT/clang"
rsync -a "$HEADERS/" "$OUT/clang/include/"
# Xcode's archives are fat (armv7 ... arm64e). A signer that sniffs CAFEBABE then tries to sign each ar slice and
# rejects the IPA ("not a little-endian 64-bit Mach-O"), and the guest only ever links arm64.
for lib in libclang_rt.ios.a libclang_rt.iossim.a; do
  lipo -archs "$RT/$lib" | tr ' ' '\n' | grep -qx arm64 || { echo "$RT/$lib has no arm64 slice" >&2; exit 1; }
  lipo -thin arm64 "$RT/$lib" -output "$OUT/$lib"
done
echo "resource-dir: $(ls "$OUT/clang/include" | wc -l | tr -d ' ') headers, clang $MAJOR -> $OUT"
