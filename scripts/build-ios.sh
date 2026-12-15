#!/usr/bin/env bash
# Steps 5/10: cross-build LLVM+clang+lld, cmark and swift-frontend as static
# libraries + executables for arm64 iOS (device) or iOS simulator, reusing the
# host build's tablegens/native tools. Run under `heavy`.
#
# usage: build-ios.sh <iossim|ios> [llvm|cmark|swift|all] [configure|build|all]
set -euo pipefail

VARIANT=${1:?iossim|ios}
WHAT=${2:-all}
PHASE=${3:-all}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/work/src"
HOST="$ROOT/work/build/host"
OUT="$ROOT/work/build/$VARIANT"
MIN_OS=17.0
# Two heavy slots share 14 cores: cap each build.
JOBS="-j${JOBS_N:-8}"
export CMAKE_POLICY_VERSION_MINIMUM=3.5

case "$VARIANT" in
  iossim) SYSROOT=iphonesimulator; TRIPLE=arm64-apple-ios$MIN_OS-simulator; SWIFT_SDK=IOS_SIMULATOR ;;
  ios)    SYSROOT=iphoneos;        TRIPLE=arm64-apple-ios$MIN_OS;           SWIFT_SDK=IOS ;;
  *) echo "bad variant $VARIANT" >&2; exit 2 ;;
esac

HOST_LLVM_BIN="$HOST/llvm-macosx-arm64/bin"
HOST_SWIFT_BIN="$HOST/swift-macosx-arm64/bin"
TC_BIN="$(dirname "$(xcrun -f clang)")"

COMMON=(
  -G Ninja
  -DCMAKE_MAKE_PROGRAM="$(command -v ninja)"
  -DCMAKE_C_COMPILER="$TC_BIN/clang" -DCMAKE_CXX_COMPILER="$TC_BIN/clang++"
  # LLVM's own cmake/platforms/iOS.cmake and Swift's CMake gate Apple-linker
  # logic on CMAKE_SYSTEM_NAME=Darwin (CMake's "iOS" makes LLVM pass ELF
  # flags like -Wl,--gc-sections). So: Darwin + iOS sysroot + explicit
  # -target; explicit SYSTEM_NAME also turns on CMAKE_CROSSCOMPILING.
  -DCMAKE_SYSTEM_NAME=Darwin
  -DCMAKE_OSX_SYSROOT="$(xcrun --show-sdk-path --sdk $SYSROOT)"
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET=
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_SHARED_LIBS=OFF
  "-DCMAKE_C_FLAGS=-target $TRIPLE -Wno-unknown-warning-option -fno-stack-protector"
  "-DCMAKE_CXX_FLAGS=-target $TRIPLE -Wno-unknown-warning-option -fno-stack-protector"
  "-DCMAKE_ASM_FLAGS=-target $TRIPLE"
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
  "-DCMAKE_IGNORE_PATH=/usr/lib;/usr/local/lib;/lib;/opt/homebrew/lib"
  -DPKG_CONFIG_EXECUTABLE=/usr/bin/false
)

LLVM_ARGS=(
  -S "$SRC/llvm-project/llvm" -B "$OUT/llvm"
  "-DLLVM_ENABLE_PROJECTS=clang;lld"
  -DLLVM_ENABLE_RUNTIMES=
  -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_TARGET_ARCH=AArch64
  -DLLVM_HOST_TRIPLE=$TRIPLE -DLLVM_DEFAULT_TARGET_TRIPLE=$TRIPLE
  -DLLVM_NATIVE_TOOL_DIR="$HOST_LLVM_BIN"
  -DLLVM_TABLEGEN="$HOST_LLVM_BIN/llvm-tblgen"
  -DCLANG_TABLEGEN="$HOST_LLVM_BIN/clang-tblgen"
  -DLLVM_ENABLE_ASSERTIONS=OFF
  # CLANG_BUILD_TOOLS=ON only so the `clang` target exists (swift's
  # libSwiftScan add_dependencies on it); we never build it.
  -DLLVM_BUILD_TOOLS=OFF -DCLANG_BUILD_TOOLS=ON
  -DLLVM_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF
  -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_DOCS=OFF -DLLVM_INCLUDE_UTILS=OFF
  -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF
  -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBPFM=OFF
  -DLLVM_ENABLE_PLUGINS=OFF -DLLVM_ENABLE_MODULES=OFF
  -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF
  -DLLVM_TOOL_SWIFT_BUILD=OFF
)

CMARK_ARGS=(
  -S "$SRC/cmark" -B "$OUT/cmark"
  -DCMARK_THREADING=ON -DCMARK_TESTS=OFF -DCMARK_SHARED=OFF -DBUILD_TESTING=OFF
)

SWIFT_ARGS=(
  -S "$SRC/swift" -B "$OUT/swift"
  -DLLVM_DIR="$OUT/llvm/lib/cmake/llvm"
  -DClang_DIR="$OUT/llvm/lib/cmake/clang"
  -DSWIFT_PATH_TO_CMARK_SOURCE="$SRC/cmark"
  -DSWIFT_PATH_TO_CMARK_BUILD="$OUT/cmark"
  -DSWIFT_PATH_TO_LIBDISPATCH_SOURCE="$SRC/swift-corelibs-libdispatch"
  -DSWIFT_PATH_TO_STRING_PROCESSING_SOURCE="$SRC/swift-experimental-string-processing"
  -DSWIFT_PATH_TO_SWIFT_SYNTAX_SOURCE="$SRC/swift-syntax"
  -DSWIFT_HOST_VARIANT=$SYSROOT
  -DSWIFT_HOST_VARIANT_SDK=$SWIFT_SDK
  -DSWIFT_HOST_VARIANT_ARCH=arm64
  -DSWIFT_HOST_TRIPLE=$TRIPLE
  -DSWIFT_SDKS=$SWIFT_SDK
  -DSWIFT_DARWIN_DEPLOYMENT_VERSION_IOS=$MIN_OS
  -DSWIFT_INCLUDE_TOOLS=ON
  -DSWIFT_BUILD_STDLIB=OFF -DSWIFT_BUILD_SDK_OVERLAY=OFF
  -DSWIFT_BUILD_DYNAMIC_STDLIB=OFF -DSWIFT_BUILD_STATIC_STDLIB=OFF
  -DSWIFT_BUILD_DYNAMIC_SDK_OVERLAY=OFF -DSWIFT_BUILD_STATIC_SDK_OVERLAY=OFF
  -DSWIFT_BUILD_SOURCEKIT=OFF -DSWIFT_BUILD_REMOTE_MIRROR=OFF
  -DSWIFT_BUILD_LIBEXEC=OFF -DSWIFT_BUILD_EXAMPLES=OFF
  -DSWIFT_INCLUDE_TESTS=OFF -DSWIFT_INCLUDE_DOCS=OFF
  # Swift-in-Swift is mandatory in 6.4.2 and swift-syntax is required to
  # even parse the macro declarations in Swift.swiftinterface; both are
  # compiled by Xcode's swiftc for the iOS target (HOSTTOOLS), swift-syntax
  # as static libs (patches/swift-0001).
  -DSWIFT_ENABLE_SWIFT_IN_SWIFT=ON -DBOOTSTRAPPING_MODE=HOSTTOOLS
  -DCMAKE_Swift_COMPILER="$TC_BIN/swiftc" -DCMAKE_Swift_COMPILER_TARGET=$TRIPLE
  -DSWIFT_BUILD_SWIFT_SYNTAX=ON -DSWIFT_COMPILER_SWIFTSYNTAX_SHARED=OFF
  -DSWIFT_ENABLE_EXPERIMENTAL_STRING_PROCESSING=ON
  -DSWIFT_ENABLE_EXPERIMENTAL_CONCURRENCY=ON
  -DSWIFT_ENABLE_EXPERIMENTAL_DISTRIBUTED=ON
  -DSWIFT_ENABLE_EXPERIMENTAL_OBSERVATION=ON
  -DSWIFT_ENABLE_EXPERIMENTAL_CXX_INTEROP=ON
  -DSWIFT_ENABLE_DISPATCH=ON
  -DLLVM_ENABLE_ASSERTIONS=OFF
  -DSWIFT_NATIVE_LLVM_TOOLS_PATH="$HOST_LLVM_BIN"
  -DLLVM_TABLEGEN="$HOST_LLVM_BIN/llvm-tblgen" -DCLANG_TABLEGEN="$HOST_LLVM_BIN/clang-tblgen"
  -DSWIFT_NATIVE_CLANG_TOOLS_PATH="$HOST_LLVM_BIN"
  -DSWIFT_NATIVE_SWIFT_TOOLS_PATH="$HOST_SWIFT_BIN"
  -DSWIFT_LIPO="$TC_BIN/lipo"
)

configure() { cmake "${COMMON[@]}" "$@"; }

run() {
  local name=$1; shift
  if [ "$PHASE" != build ]; then
    configure "$@"
  fi
  if [ "$PHASE" != configure ]; then
    case $name in
      # Every static lib (Swift links a subset), clang's builtin headers, and
      # the lld executable, whose link proves the static lld/LLVM lib set.
      llvm)  ninja -C "$OUT/llvm" $JOBS clang-resource-headers lld \
               $(ninja -C "$OUT/llvm" -t targets all | awk -F: '/^lib\/lib[A-Za-z0-9_]+\.a:/{print $1}' | sort -u) ;;
      cmark) ninja -C "$OUT/cmark" $JOBS ;;
      swift) ninja -C "$OUT/swift" $JOBS swift-frontend ;;
    esac
  fi
}

mkdir -p "$OUT"
case $WHAT in
  llvm)  run llvm "${LLVM_ARGS[@]}" ;;
  cmark) run cmark "${CMARK_ARGS[@]}" ;;
  swift) run swift "${SWIFT_ARGS[@]}" ;;
  all)   run llvm "${LLVM_ARGS[@]}"; run cmark "${CMARK_ARGS[@]}"; run swift "${SWIFT_ARGS[@]}" ;;
  *) echo "bad target $WHAT" >&2; exit 2 ;;
esac
