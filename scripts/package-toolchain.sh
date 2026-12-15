#!/usr/bin/env bash
# Step 6: merge the static libs/objects that make up swift-frontend and lld
# (taken from their final link commands) plus the C shim into one static
# library per platform, then wrap the built variants in ToolchainKit.xcframework.
#
# usage: package-toolchain.sh <iossim|ios>...   (e.g. iossim ios)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/work/src"
DIST="$ROOT/work/dist"
HEADERS="$DIST/ToolchainKit-headers"
MIN_OS=17.0
mkdir -p "$DIST" "$HEADERS" "$ROOT/notes"

cp "$ROOT/host/Toolchain/ToolchainShim.h" "$HEADERS/"
cat > "$HEADERS/module.modulemap" <<'EOF'
module ToolchainKit {
  header "ToolchainShim.h"
  export *
}
EOF

# Inputs (.a/.o, resolved to absolute paths) of the final link of `target`.
link_inputs() {
  local dir=$1 target=$2
  (cd "$dir" && ninja -t commands "$target" | tail -1 | tr ' ' '\n' |
    grep -E '\.(a|o)$' | while read -r p; do
      case $p in /*) echo "$p" ;; *) echo "$dir/$p" ;; esac
    done)
}

package_variant() {
  local variant=$1 triple sdk
  case $variant in
    iossim) triple=arm64-apple-ios$MIN_OS-simulator; sdk=iphonesimulator ;;
    ios)    triple=arm64-apple-ios$MIN_OS;           sdk=iphoneos ;;
  esac
  local B="$ROOT/work/build/$variant" W="$DIST/pkg-$variant"
  rm -rf "$W"; mkdir -p "$W"

  xcrun clang++ -c -std=c++17 -O2 -fno-rtti -fno-exceptions -DNDEBUG \
    -target "$triple" -isysroot "$(xcrun --show-sdk-path --sdk $sdk)" \
    -I "$SRC/swift/include" -I "$B/swift/include" \
    -I "$SRC/llvm-project/llvm/include" -I "$B/llvm/include" \
    -I "$SRC/llvm-project/clang/include" -I "$B/llvm/tools/clang/include" \
    -I "$SRC/llvm-project/lld/include" \
    "$ROOT/host/Toolchain/ToolchainShim.cpp" -o "$W/ToolchainShim.o"

  { link_inputs "$B/swift" swift-frontend; link_inputs "$B/llvm" lld; } |
    awk '!seen[$0]++' > "$W/inputs.txt"
  # The executables' own main() objects must not come along.
  grep -vE '/driver(\.cpp)?\.o$|/lld\.cpp\.o$|/lld-driver\.cpp\.o$' "$W/inputs.txt" > "$W/inputs.lib.txt"

  xcrun libtool -static -no_warning_for_no_symbols -o "$W/libToolchainKit.a" \
    "$W/ToolchainShim.o" $(cat "$W/inputs.lib.txt") 2> "$W/libtool.log" || { cat "$W/libtool.log" >&2; exit 1; }
  echo "$variant: $(wc -l < "$W/inputs.lib.txt") inputs, $(du -h "$W/libToolchainKit.a" | cut -f1)"
}

XCF_ARGS=()
for v in "$@"; do
  package_variant "$v"
  XCF_ARGS+=(-library "$DIST/pkg-$v/libToolchainKit.a" -headers "$HEADERS")
done
rm -rf "$DIST/ToolchainKit.xcframework"
xcodebuild -create-xcframework "${XCF_ARGS[@]}" -output "$DIST/ToolchainKit.xcframework" > /dev/null
du -sh "$DIST/ToolchainKit.xcframework"
