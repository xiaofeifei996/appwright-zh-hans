# Prior art (searched 2026-12-01)

- **holzschu/llvm-project** (https://github.com/holzschu/llvm-project): LLVM+clang
  ported to run inside ios_system (a-Shell). Builds libLLVM/libclang dylibs for
  iOS + simulator. C/C++ only, no Swift frontend. Useful as a reference for
  `#if TARGET_OS_IPHONE` guards around fork/exec in LLVM Support.
- **light-tech/LLVM-On-iOS**: LLVM/clang as an iOS xcframework, interpreter-style
  demo. No Swift.
- **Swift forums "(Un)official support for Swift 5.10.1 toolchain on iOS"**
  (https://forums.swift.org/t/un-official-support-for-swift-5-10-1-toolchain-on-ios/73189):
  built inside UTM SE (an emulated Linux VM) on an iPhone 14, 10+ h. Not native,
  not in-process, nothing reusable for us.
- **lld Mach-O** (https://lld.llvm.org/MachO): drop-in ld64 replacement; Chromium
  links all its macOS/iOS builds with it
  (https://chromium.googlesource.com/chromium/src.git/+/main/docs/apple_platform_linkers.md).
  No public example of lld embedded in an iOS app via `lld::lldMain`.
- Found no public project that runs `swift-frontend` natively in-process on an
  iPhone/iPad. Swift Playgrounds ships its own (closed) arrangement.

Conclusion: nothing to reuse wholesale; build from swift-6.4.2-RELEASE sources
per the plan, consulting holzschu's guards if subprocess code blocks the build.

# Finding: SwiftUI `@State` is a macro in SDK 27.2

`SwiftUICore.swiftinterface` declares `public macro State() =
#externalMacro(module: "SwiftUIMacros", type: "StateMacro")` alongside the
`State<Value>` property-wrapper struct; `@State var x` resolves to the macro and
needs the `SwiftUIMacros` compiler plugin, which only exists as a macOS host
dylib in Xcode (`.../iPhoneOS.platform/Developer/usr/lib/swift/host/plugins`).
On-device compiles therefore cannot use `@State` (or `@Observable`, `#Preview`)
without an iOS build of Apple's closed-source macro plugins. `samples/app.swift`
uses `private let count = State(initialValue: 0)` + `count.wrappedValue` instead.
Stage-2 impact: an on-device agent must avoid SwiftUI macros, or ship
pre-expanded sources, or reimplement the macros (they are simple accessor/peer
macros) as an in-process plugin.

# Finding: Swift-in-Swift is mandatory at swift-6.4.2

`lib/SILOptimizer/PassManager/PassManager.cpp:45`: `#error "Building the
compiler without Swift sources is not supported anymore"` when
`SWIFT_ENABLE_SWIFT_IN_SWIFT=OFF`. Fallback (plan decision 2): build
SwiftCompilerSources with Xcode's swiftc (`BOOTSTRAPPING_MODE=HOSTTOOLS`).
`SwiftCompilerSources/CMakeLists.txt` already derives `-target`/`-sdk` from
`SWIFT_HOST_VARIANT_SDK`, so the iOS cross-build needs no source port.
Consequence: the on-device compiler links the Swift runtime (OS-provided on
iOS 17+) — fine for an app.
