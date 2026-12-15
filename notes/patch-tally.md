# Patch tally (kill criterion: CMake/build-system edits + ~10 small `#if` guards)

Source (C/C++/Swift) patches to swift / llvm-project: **1** (3 lines removed).
CMake patches: **1** (`patches/swift-0001-compiler-swiftsyntax-static-option.patch`).

## Source patches
1. `llvm-project/lld/MachO/InputFiles.cpp` `checkCompatibility()`: swiftlang's
   fork has a "Swift LLVM fork downstream change" that unconditionally errors
   "This version of lld does not support linking for platform …" for any input
   with a platform load command, i.e. it disables lld Mach-O for real Apple
   targets. Removed the early-return (upstream behavior restored).
   `patches/llvm-0001-lld-macho-remove-platform-killswitch.patch`.

## Data transform (SDK slice, no source change)
- iPhoneOS 27.2 `.tbd`s list only `arm64e-ios, arm64e.x1-ios` (104/104 in the
  slice; simulator tbds have `arm64-ios-simulator`). LLVM TextAPI rejects
  `arm64e.x1` ("unknown target") and lld needs an `arm64` slice; Apple's ld
  links arm64 against arm64e stubs. `make-sdk-slice.py` rewrites target lists
  to `[ arm64-ios, arm64e-ios ]` (drops arm64e.x1). Stage 2 does this offline.

## CMake patches
1. `swift/lib/CompilerSwiftSyntax/CMakeLists.txt`: `BUILD_SHARED_LIBS ON` was
   hard-coded for the compiler's swift-syntax; made it a cache option
   (`SWIFT_COMPILER_SWIFTSYNTAX_SHARED`, default ON) so the iOS build gets
   static libs for the in-process xcframework.

## Build-configuration changes (no source edits)
1. iOS cross-builds use `CMAKE_SYSTEM_NAME=Darwin` + iOS SDK sysroot +
   `-target arm64-apple-ios17.0[-simulator]` in C/CXX/ASM flags (LLVM's own
   `llvm/cmake/platforms/iOS.cmake` recipe). With CMake's `iOS` system name,
   LLVM's `AddLLVM.cmake`/`HandleLLVMOptions.cmake` (checks `MATCHES "Darwin"`)
   passed ELF flags (`-Wl,--gc-sections`, `-z defs`) and the Apple-fork
   `libIndexStore.dylib` link failed; Swift's CMake has 32 such Darwin checks.
2. `CMAKE_POLICY_VERSION_MINIMUM=3.5` (Homebrew CMake 4.0.1 rejects old
   `cmake_minimum_required`).
3. iOS LLVM build targets only static libs + `clang-resource-headers` + `lld`.
4. Swift-in-Swift ON (`BOOTSTRAPPING_MODE=HOSTTOOLS`): 6.4.2 hard-errors
   without it (`PassManager.cpp:45 #error`). SwiftCompilerSources and
   swift-syntax are compiled by Xcode 27.2's swiftc for the iOS target.
5. `SWIFT_BUILD_SWIFT_SYNTAX=ON`: without it the frontend rejects the macro
   *declarations* in the SDK's `Swift.swiftinterface` ("macros are not
   supported in this compiler", `TypeCheckMacros.cpp:247`) — even hello fails.
6. cmark: `BUILD_TESTING=OFF` (api_test calls `system()`, unavailable on iOS).

## Spike 2a: Apple macro plugins in-process (`scripts/retag-plugins.sh`)
Compiler/shim source patches: **0** (so far). All changes are binary-level on
Apple's dylibs, plus one 30-line C shim dylib. Applied to the 13 platform
plugins, `libAppIntentSchemas`, Apple's `libSwiftInProcPluginServer` and the
12 host swift-syntax dylibs they pull in (27 dylibs).

| Kind | Count | What |
|---|---|---|
| Binary re-tag | 27 dylibs | `vtool -set-build-version` MACOS → IOS / IOSSIMULATOR, minos 17.0, sdk 27.2 |
| Load-path rewrite | 13 dylibs | `install_name_tool -change`: macOS bundle paths `X.framework/Versions/A|C/X` → iOS flat `X.framework/X` (Foundation, CoreFoundation, CryptoKit, private GRDBInternal) |
| Load-path rewrite | 4 dylibs | server + swift-syntax: `@rpath/XcodeDefaultTools-6.4.2.1.9/../libX` → `@rpath/libX`; every dylib gets `-id @rpath/<name>` and an `@loader_path` rpath |
| Shim dylib | 1 (30 lines C) | `host/MacroCompat/MacroOSCompat.c` → `libMacroOSCompat.dylib`: re-exports the OS `libswiftCore` and adds `Swift._stdlib_isOSVersionAtLeastOrVariantVersionAtLeast`, which zippered macOS binaries import and iOS's libswiftCore lacks. 10 dylibs bind libswiftCore through it (`install_name_tool -change`). Still one Swift runtime in the process. |
| Re-sign | all | `codesign --remove-signature`, then ad hoc (sim) / with the app (device) |

Host-app changes (not compiler patches): the frontend argv gains
`-in-process-plugin-server-path <Frameworks>/libSwiftInProcPluginServer.dylib -plugin-path <Frameworks>`;
the build phase embeds the 28 dylibs in `Frameworks/`.
