# Sizes and build facts (steps 3, 5, 6, 7, 8, 10)

Source: swift-6.4.2-RELEASE (swift 83eb124, llvm-project fb5f84d), Xcode 27.2
(27B52) as the host/cross compiler, CMake 4.0.1, Ninja. Dionysus (14 cores,
64 GB) shared with other jobs; load average 50–390 throughout.

## Cross-built toolchain (static, arm64, minos 17.0)
| | iossim (platform 7) | ios (platform 2) |
|---|---|---|
| `swift-frontend` executable (link proof) | 156.1 MB | 154.5 MB |
| `lld` executable (link proof) | 57.6 MB | 56.9 MB |
| `libToolchainKit.a` (169 static libs + shim, libtool) | 373.0 MB | 372.4 MB |
| xcframework slice on disk | 364 MB | 364 MB |

`ToolchainKit.xcframework` (both slices): 711 MB on disk. The archive is
mostly unreferenced code (lld COFF/ELF/Wasm/MinGW, clang tooling); the final
app link keeps only what's reachable.

## Host app (`OnDeviceSwift`)
- Device archive (Release, stripped, unsigned): app binary **110.7 MB**
  (`__TEXT` 100.5 MB, `__DATA_CONST` 3.2 MB, `__DATA` 2.3 MB, `__LINKEDIT` 6.2 MB);
  `.app` 179 MB = binary + iphoneos slice 58 MB (du; 53.1 MB apparent) +
  ResourceDir 15 MB (clang builtin headers, unpruned, + `libclang_rt.ios.a`).
  `work/dist/OnDeviceSwift.xcarchive` = 223 MB (incl. dSYM).
- Simulator Release build (unstripped): binary 155.9 MB; `.app` 281 MB (both slices).
- Links: libc++, Foundation, UIKit, SwiftUI, Combine, libobjc, libswift* (all OS-provided).
- Entitlement `com.apple.developer.kernel.increased-memory-limit` in
  `host/OnDeviceSwift.entitlements` (applied at signing time, step 11).

## Per-run data
- Cold module cache: hello 16 MB, SwiftUI app 171 MB (in `Library/Caches`).
- SDK slice: iphoneos 53.1 MB / 2102 files; iphonesimulator 52.6 MB / 2134 files.

## Build times (wall clock, contended host — treat as upper bounds)
- Host build-script (LLVM+clang+lld+cmark+swift, swift-syntax, HOSTTOOLS): first
  pass ~75 min incl. LLVM; each Swift-only reconfigure/rebuild ~34–37 min.
- iossim LLVM/clang/lld static libs: ~56 min; iossim Swift (1159 steps): ~53 min.
- ios LLVM: ~53 min; ios Swift: ~23 min.

## Build-system choices that mattered
See `patch-tally.md`. Summary: CMAKE_SYSTEM_NAME=Darwin + iOS sysroot +
`-target`; Swift-in-Swift via Xcode's swiftc (HOSTTOOLS); swift-syntax ON and
static on iOS; LLVM_TABLEGEN/CLANG_TABLEGEN + SWIFT_NATIVE_* from the host
build; CLANG_BUILD_TOOLS=ON only to define the `clang` target.
