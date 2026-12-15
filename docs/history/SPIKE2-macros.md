# Spike 2a: Apple's macro plugins running in-process on iOS

Owner: Evan. Created 2026-12-02. Status: feasibility spike, POC only. Builds on spike 1 (`SPIKE.md`, `RESULTS.md`: GO).

## Question
Can the compiler, running in-process in the iOS app, expand macros by loading
**Apple's own macro plugin binaries** taken from Xcode, after re-tagging them
for iOS? Evan has ruled out rewriting macros by hand. Every macro Apple ships
must work with no per-macro code.

## Approach (Evan approved 2026-12-02)
1. Inventory Xcode 27.2's macro plugins (`usr/lib/swift/host/plugins`, platform
   `Developer/usr/lib/swift/host/plugins`, and the like) and their full dependency
   closure (`otool -L`, `nm -u`), e.g. swift-syntax dylibs and Foundation. Flag any
   macOS-only dependency.
2. Re-tag each plugin and dependency with `vtool -set-build-version`. Use
   platform IOS for device and IOSSIMULATOR for the simulator. Wrap each one as
   an embedded framework and sign it with the app.
3. Have the in-process `swift-frontend` load them with no subprocess. Use the
   compiler's in-process plugin server (`-in-process-plugin-server-path` +
   `-plugin-path` / `-load-plugin-library`), built for iOS or linked into the
   shim. Small compiler or shim patches are allowed; record each one in
   `notes/patch-tally.md`.
4. Add `samples/macros.swift`, a SwiftUI app that uses `@State`, `@Observable`,
   `@Entry`, `#Preview` and every other macro the inventory lists as commonly
   used in app code. Compile and link it in-app on the simulator. Compare the
   output with Xcode's (`otool -L`, `nm -u`), run it on the simulator, and take
   a screenshot.
5. Device: build the IPA (same packaging as spike 1) and hand it to Evan. Share
   it via Drive (it's over the chat size limit),
   then stop and wait for his results zip.

## Measure
For each plugin: whether it loads, its size, and its dependencies. Added app
size. Frontend time and peak footprint for `macros.swift`, cold and warm,
against the spike-1 app sample.

## Kill criteria
Stop and report, with no heroics, if any of these happens:
- A plugin needs a macOS-only framework or symbol that iOS lacks, and no
  stub or shim fixes it.
- dyld or code signing on the simulator or device refuses re-tagged dylibs,
  even when they are signed inside the app bundle.
- Loading plugins without a subprocess needs more than a small compiler patch
  (rough guide: about 200 lines).

If a kill criterion hits, the fallback is a compatible reimplementation of
the macros, with the explore research in `notes/macro-research.md`. Write up
how large that would be, but don't start it.

## Out of scope
- Macros the agent writes itself.
- The prebuilt module cache.
- Signing or running output on device.

## Deliverable
A "Spike 2a" section in `RESULTS.md` (append to it). It gives a go/no-go, a
per-plugin load table, sizes, timings, the patch tally, blockers, and the next
step. Commit as you go. Wrap toolchain rebuilds in `heavy` and run them in the
background.
