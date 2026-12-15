# Spike 1: Swift toolchain running in-process on iOS

Owner: Evan. Created 2026-12-01. Status: feasibility spike, POC only.

## Context
Long-term idea: an on-device coding agent that writes Swift, compiles it on the
iPhone, signs it, and runs it (inside a LiveContainer-style host, later real
install via SideStore). Distribution would be sideload only (SideStore/AltStore),
so private APIs and non-App-Store behavior are fine.

Prior art: Bitrig (YC) does AI-built SwiftUI apps on iPhone via a custom Swift
*interpreter*, not a compiler. No known public project does real on-device
compile + sign + run. LLVM has been built for iOS (github.com/light-tech/LLVM-On-iOS).

## This spike answers ONE question
Can the Swift compiler (swift-frontend) plus a linker run **in-process** inside a
sandboxed iOS app and turn a hello-world `.swift` (ideally a minimal SwiftUI app)
into a valid arm64 iOS Mach-O, within iOS memory limits?

Stages 2+ (zsign signing, running in LiveContainer, agent loop, SideStore
install) are OUT of scope. Don't build them.

## Constraints to respect
- Sandboxed apps can't posix_spawn/fork. Verify this on the current iOS, but
  assume the compiler and linker must be linked in as libraries and called in-process.
- No JIT needed: the output is a file on disk, not executed memory.
- Needs an iOS SDK slice on device (Swift stdlib/SwiftUI .swiftmodule/.swiftinterface,
  .tbd stubs). Measure the minimum size.
- Linker options: ld64 (Apple open source), lld (Mach-O port), or Apple's ld-prime;
  pick whichever builds for iphoneos, and justify the choice.
- Memory: foreground jetsam limit; the `com.apple.developer.kernel.increased-memory-limit`
  entitlement is available to dev-cert apps. Measure peak RSS.

## Plan
1. Research first (don't skip): find existing iOS builds of swift-frontend or LLVM
   (light-tech LLVM-On-iOS, a-Shell/ios_system, Swift Playgrounds internals,
   anything recent) and reuse them where possible.
2. Cross-compile the toolchain libraries for arm64 iphoneos AND arm64 iphonesimulator.
3. A minimal host app with one button: compile bundled `hello.swift` → link → write
   the Mach-O to Documents, then show the log, timings and peak memory.
4. Prove it on the iOS Simulator first (Dionysus, Apple Silicon).
5. Device: no iPhone is connected to Dionysus. When a device build is ready, stop
   and hand Evan the IPA. He'll sideload it.
   Signing on Dionysus must be manual: team 52M9C6892K, pin the exact cert SHA.
6. Verify the output: `otool -hl`/`file` show a well-formed arm64 iOS executable.
   Bonus: copy it off and confirm it runs once it's signed (e.g. on the simulator).

## Kill criteria
Stop and report (no heroics) if any of these happens:
- The toolchain can't be built for iphoneos without a rewrite (more than patching the build system).
- Peak memory for hello-world SwiftUI exceeds what a dev-cert app can get.
- In-process linking is impossible on iOS.

## Deliverable
`RESULTS.md`: go/no-go, what worked, sizes (toolchain plus SDK slice), compile time
and peak memory (simulator, and device if Evan sideloaded it), the blockers hit, and
the recommended path for stage 2. Commit as you go. Use `heavy` for toolchain
builds (long, CPU-heavy) and launch them in the background.
