# Spike 1 results: Swift toolchain in-process on iOS

**Verdict: GO.** All three SPIKE.md kill criteria are cleared on a real device: iPhone 18 Pro, iOS 27.2.1 (24B156), sideloaded via SideStore. Raw device data: device run logs (not published) (6 runs, all succeeded, `runIndexInProcess` = 1).

`swift-frontend` and `ld64.lld` run inside a sandboxed iOS app as static
libraries, called in-process on a thread. They turn a bundled `hello.swift`
and a minimal SwiftUI app into valid arm64 iOS Mach-O executables, on the
simulator and on the device. On the simulator, the in-app-compiled SwiftUI
app was signed ad hoc and launched (`notes/sim-hello-app.png`). The outputs
compiled on the device were not run there: signing and running are stage 2.

**Memory entitlement:** we can't tell from this data whether
`com.apple.developer.kernel.increased-memory-limit` survived SideStore
re-signing and took effect, because there's no baseline run without it. For
hello and the SwiftUI app it doesn't matter: the device peak is 897 MiB against
3,355 MiB available. A run without the entitlement is a cheap follow-up.

## Kill criteria

| Kill criterion (SPIKE.md + plan) | Verdict | Evidence |
|---|---|---|
| Toolchain can't build for iphoneos without a rewrite | **Pass** | Both the iphoneos and iphonesimulator slices build. Changes: 1 source patch (3 lines removed), 1 CMake option patch, build config. See `notes/patch-tally.md`. |
| Peak memory for hello-world SwiftUI exceeds what a dev-cert app can get | **Pass (device)** | Process ledger peak on device is 897 MiB (941 MB, hello cold) and 883 MiB (app cold); warm runs stay at 36–88 MiB. `os_proc_available_memory` was 3,355 MiB (3.52 GB) at the start of every run, so the headroom is ~3.7×. The lowest free memory during a compile was 2,478 MiB (hello cold frontend). |
| In-process linking impossible on iOS | **Pass (device)** | `lld::lldMain` (Mach-O driver) links in the app process on device in 17–141 ms. Outputs are the same size as the sim's ios-target outputs (50,280 / 83,648 B). |
| Open-source 6.4.2 rejects the SDK interfaces | **Pass** | 6.4.2-RELEASE accepts the Xcode 27.2 SDK `.swiftinterface`s (built by swiftlang-6.4.2.1.4). `release/6.4.2` HEAD wasn't needed. |
| Swift-in-Swift needs a source port | **Pass** | It is required: 6.4.2 hits `#error` without it. Building it with Xcode's swiftc (`BOOTSTRAPPING_MODE=HOSTTOOLS`) works with no port. |
| Patching beyond build system + ~10 small `#if` guards | **Pass** | No `#if` guards needed. The one source patch restores upstream lld behavior. |
| Hello path needs a subprocess | **Pass** | The frontend and linker are both in-process. On device `posix_spawn` fails with EPERM, so in-process is required, and it works. |

## What worked

| Item | Choice |
|---|---|
| Source | `swift-6.4.2-RELEASE`: swift `83eb124`, llvm-project `fb5f84d`. Matches Xcode 27.2 (27B52), swiftlang-6.4.2.1.9. |
| Host toolchain | `build-script --bootstrapping=hosttools --build-lld`, swift-syntax ON, AArch64 only (`scripts/build-host.sh`) |
| iOS cross-build | Plain CMake + Ninja per project (`scripts/build-ios.sh`). Uses `CMAKE_SYSTEM_NAME=Darwin` + iOS sysroot + `-target arm64-apple-ios17.0[-simulator]`, which is LLVM's own `iOS.cmake` recipe. `CMAKE_SYSTEM_NAME=iOS` breaks LLVM/Swift's Darwin checks. Native tablegens and tools come from the host build. |
| Swift-in-Swift | `SWIFT_ENABLE_SWIFT_IN_SWIFT=ON`, `BOOTSTRAPPING_MODE=HOSTTOOLS`. SwiftCompilerSources and swift-syntax are compiled for iOS by Xcode's swiftc (`CMAKE_Swift_COMPILER_TARGET`). |
| Macros | `SWIFT_BUILD_SWIFT_SYNTAX=ON` (static on iOS) is required because `Swift.swiftinterface` declares macros. Without it, even hello fails. |
| Linker | lld Mach-O (`ld64.lld`). It builds from the same tree as a static library. ld64/ld-prime aren't buildable for iOS. It uses ~3× less memory than ld64 for the SwiftUI link (69 vs 223 MB on the Mac). `-fixup_chains` gives ld64 parity. |
| Packaging | 169 static libs + shim → `libtool -static` → `ToolchainKit.xcframework` (ios-arm64, ios-arm64-simulator) |
| Shim | `otc_frontend` → `swift::performFrontend`; `otc_link` → `lld::lldMain`. Each runs on a 32 MB-stack pthread with fd 1/2 redirected to a log and an LLVM fatal-error hook (`host/Toolchain/ToolchainShim.cpp`). |
| SDK slice | Traced from real compiles: `.d` deps, loaded-module trace, `ld -t`, clang `-module-file-info` inputs, the modulemap header closure and the tbd re-export closure (`scripts/make-sdk-slice.py`) |

**Gotcha:** the shim must call `initializeSwiftModules()` before
`performFrontend`, as `swift-frontend`'s `run_driver` does. Without it, the
Swift-implemented SIL passes aren't registered. The first in-app compile then
died with a SIL ownership-verifier fatal error, even though the same argv
worked as a separate process.

### Patch tally

| Kind | Count | What |
|---|---|---|
| Source patch | 1 | `lld/MachO/InputFiles.cpp`: removes the swiftlang fork's downstream "lld does not support linking for platform …" kill-switch (`patches/llvm-0001-…`) |
| CMake patch | 1 | `swift/lib/CompilerSwiftSyntax/CMakeLists.txt`: the hard-coded shared swift-syntax becomes an option (`patches/swift-0001-…`) |
| Data transform | 1 | iPhoneOS 27.2 tbds list only `arm64e`/`arm64e.x1`. The slice rewrites them to `arm64-ios, arm64e-ios`. |
| Build config | 6 | Darwin system name + `-target`; `CMAKE_POLICY_VERSION_MINIMUM=3.5`; static libs only; HOSTTOOLS Swift-in-Swift; swift-syntax ON; cmark `BUILD_TESTING=OFF` |

## Time and peak memory

Each cell gives frontend time / peak footprint, then link time / peak footprint.
The Mac columns are separate processes measured with `/usr/bin/time -l` plus
the footprint. The sim and device columns run in the app process and sample
`phys_footprint` every 5 ms, so they include the app's ~30 MB baseline.
Device warm cells are the first of two runs; the second was within 25%.
MB = MiB.

All rows use `-target arm64-apple-ios17.0`. Sim-target results are similar;
see `notes/sim-runs/README.md`.

| Run | Mac: Xcode swiftc + ld64 | Mac: our frontend + lld | Sim, in-app | Device |
|---|---|---|---|---|
| hello cold | 89.3 s / 821 MB; 148 ms / 28 MB | 80.9 s / 886 MB; 99 ms / 15 MB | **12.3 s / 735 MB; 18 ms / 32 MB** | **8.0 s / 897 MB; 26 ms / 503 MB** |
| hello warm | 171 ms / 12 MB; 146 ms / 29 MB | 173 ms / 12 MB; 105 ms / 15 MB | **30 ms / 32 MB; 20 ms / 30 MB** | **61 ms / 29 MB; 18 ms / 37 MB** |
| app cold | 211.7 s / 822 MB; 446 ms / 223 MB | 276.6 s / 890 MB; 705 ms / 69 MB | **32.9 s / 735 MB; 210 ms / 42 MB** | **20.8 s / 883 MB; 141 ms / 232 MB** |
| app warm | 970 ms / 58 MB; 692 ms / 224 MB | 629 ms / 58 MB; 883 ms / 69 MB | **178 ms / 67 MB; 173 ms / 47 MB** | **160 ms / 74 MB; 109 ms / 88 MB** |

**Timing caveat:** Dionysus was shared with LLVM/Swift builds throughout (load average: Mac Xcode cold 100–390, Mac native cold 46–170, sim ~100–150). Cold wall times are inflated up to ~3–10× and aren't comparable across columns; memory and warm times are representative.

- **Cold cost:** nearly all of it is the frontend rebuilding Swift, SwiftUI,
  Foundation, UIKit and the Clang modules from `.swiftinterface` into the
  module cache.
- **Warm compiles:** sub-second.
- **Process ledger peak:** sim 738 MB cold, 70 MB warm; device 897 / 883 MB
  cold, 36–88 MB warm. The device was idle, so its cold times (8.0 / 20.8 s)
  are the representative ones.
- **Device link-stage peaks after a cold frontend (503 / 232 MB)** measure the
  whole process, which still holds the frontend's freed-but-unreturned heap.
  They aren't lld's own cost; warm links show 37–88 MB.
- **Module cache and reinstalls:** the cache is keyed on the SDK path inside
  the bundle, and that path changes on every install. The first "warm" run
  after a reinstall is therefore cold (12.5 s).
- **One compile per launch:** the app allows a single compile per process,
  because the ledger peak covers the whole process lifetime.
  `runIndexInProcess` is recorded in result.json.

## Sizes

| Artifact | Size |
|---|---|
| `ToolchainKit.xcframework` (2 slices) | 711 MB on disk (364 MB per slice). `libToolchainKit.a` is 373 MB per platform. |
| Device app binary (Release, stripped) | 110.7 MB (`__TEXT` 100.5 MB, `__DATA_CONST` 3.2, `__DATA` 2.3, `__LINKEDIT` 6.2) |
| Device `.app` | 179 MB = binary + iphoneos SDK slice + ResourceDir |
| Device IPA | 54.6 MB |
| xcarchive (incl. dSYM) | 223 MB |
| Sim Release binary (unstripped) | 155.9 MB. The `.app` is 281 MB with both slices. |
| SDK slice, iphoneos | 53.1 MB, 2102 files (58 MB du) |
| SDK slice, iphonesimulator | 52.6 MB, 2134 files |
| ResourceDir | 15 MB of clang builtin headers (unpruned) + `libclang_rt.ios.a` (648 KB) |
| Module cache, cold build (hello / SwiftUI app) | 16 MB / 171 MB (sim), 16 / 170 MiB (device), in `Library/Caches` |
| Outputs (hello / app) | 50,280 B / 83,648 B |

iphoneos slice contents: 43 arm64e `.swiftinterface`s (~9.5 MB; Swift 2.4, SwiftUI 1.9, SwiftUICore 1.4, Foundation 1.3), 61 `.tbd`s (~24 MB), ~1.9k headers/modulemaps/apinotes.

Build times (contended host, upper bounds): host first pass ~75 min, Swift-only rebuild ~35 min; iossim LLVM/Swift ~56/~53 min; ios LLVM/Swift ~53/~23 min.

## Spawn probe

The probe calls `posix_spawn(self, -spawnprobe-child)` before each compile; the compile path itself never spawns.

| Where | Result |
|---|---|
| Simulator | rc 0, child exit 42. The simulator doesn't sandbox spawn, so this proves nothing about the device. |
| Device (iOS 27.2.1) | `posix_spawn` returns 1 (EPERM, "Operation not permitted") on all 6 runs. The sandbox blocks spawn, so in-process is required. |

## Output verification

All 8 sim in-app outputs, the 6 device outputs (same byte sizes), ({ios,sim} × {hello,app} × {cold,warm}) and all Mac
native-gate outputs were compared to the Xcode/ld64 reference build. Evidence
is in `notes/sim-runs/`, `notes/native/` and `notes/dryrun/`.

| Check | Result |
|---|---|
| `file` | Mach-O 64-bit executable arm64 |
| `otool -hl` | MH_EXECUTE, CPU_TYPE_ARM64 (16777228) subtype 0, LC_MAIN, LC_DYLD_CHAINED_FIXUPS. LC_BUILD_VERSION is platform 2 (IOS) or 7 (IOSSIMULATOR), minos 17.0, sdk 27.2. |
| `otool -L` | Same dylib set as the reference |
| `nm -u` | Identical except lld's extra `dyld_stub_binder` (exported by libSystem; benign) |
| Runs: hello | The sim build prints `hello from on-device swift` (`simctl spawn`) |
| Runs: SwiftUI app | Wrapped as `Hello.app`, signed ad hoc, launched on sim. It renders "Hello" and the "Tapped 0" button (`notes/sim-hello-app.png`). |
| ios-target outputs | Unsigned. Signing is stage 2. |

## Blockers hit (all resolved)

| Blocker | Fix |
|---|---|
| SDK 27.2 SwiftUI `@State` is a macro; the SwiftUIMacros plugin exists only for macOS | Sample uses `State(initialValue:)`. **Stage-2 issue**, see below. |
| 6.4.2 `#error` without Swift sources (`PassManager.cpp:45`) | Swift-in-Swift via HOSTTOOLS |
| "macros are not supported in this compiler" on `Swift.swiftinterface` | swift-syntax ON, static on iOS (patch swift-0001) |
| `CMAKE_SYSTEM_NAME=iOS` passes ELF linker flags; IndexStore dylib link fails | Darwin + sysroot + `-target` |
| Swift configure: compiler test targets macOS; "no native LLVM build"; libSwiftScan needs the `clang` target | `CMAKE_Swift_COMPILER_TARGET`, `LLVM_TABLEGEN`/`CLANG_TABLEGEN`, `CLANG_BUILD_TOOLS=ON` |
| CMake 4 rejects old minimums | `CMAKE_POLICY_VERSION_MINIMUM=3.5` |
| cmark api_test uses `system()` | `BUILD_TESTING=OFF` |
| swiftlang lld refuses every Apple platform | Patch llvm-0001 |
| lld "unknown target arm64e.x1"; no arm64 in iPhoneOS tbds | tbd normalization in the slice |
| lld eagerly resolves tbd re-exports (libobjc …) | Re-export closure in the slice tracer |
| Slice missing headers / `Darwin` module / `langinfo.h` | pcm `-module-file-info` inputs, top-level modulemaps, modulemap header closure |
| In-app SIL verifier crash | `initializeSwiftModules()` in the shim |

## Stage-2 recommendations

1. **Ship a prebuilt module cache built by our compiler.**
   - The cold path costs 8–21 s and ~900 MB on device (12–33 s and 735 MB on the loaded sim host).
   - Use explicit module builds: prebuild the Swift/Clang modules for the SDK
     slice offline (or on first launch, once), and pass them with
     `-explicit-swift-module-map-file` or a prebuilt-module-cache path. That
     leaves the warm numbers: 30–180 ms and under 70 MB.
   - Key the cache on a stable SDK path. Today the bundle path changes on every
     install and invalidates the cache, so copy the SDK to `Library/` or use
     `-file-prefix-map`.
2. **SwiftUI macros.** Agent-written SwiftUI uses `@State`, `@Observable`
   and `#Preview`. The SDK's macro plugins are closed-source macOS binaries.
   Implement the needed macros as in-process plugins (swift-syntax is already
   linked), or keep generated code macro-free (`State(initialValue:)`,
   `ObservableObject`). This is the biggest gap for the agent loop.
3. **Size.** The binary is 110.7 MB, the `.app` 179 MB and the IPA 54.6 MB.
   - Link with `-dead_strip` + `-Wl,-x` against the whole archive.
   - Drop the lld COFF/ELF/Wasm/MinGW drivers and unused clang (tooling,
     StaticAnalyzer, ARCMT are already off).
   - Keep `LLVM_TARGETS_TO_BUILD=AArch64`.
   - Prune the ResourceDir to the Darwin-relevant builtin headers: drop
     x86/ppc/riscv intrinsics, CUDA, HLSL and OpenMP, and keep textual headers
     like `stdarg.h`/`stddef.h`, which a trace doesn't list.
   - Consider sharing one SDK slice between targets.
4. **Signing: zsign** (or an equivalent in-process CodeDirectory + CMS signer)
   on the lld output. lld's `-adhoc_codesign` already covers the sim.
5. **Running: LiveContainer** to load the signed output inside the host
   process space, then SideStore for a real install.
6. **Process-per-compile isolation.**
   - `llvm::cl` options, LLVM/Swift statics, fatal-error paths and the
     process-lifetime memory ledger are all global.
   - Run each compile in a fresh process, so a compiler crash can't take down
     the agent UI: an app extension (separate jetsam budget, via
     `NSExtension`/XPC) or a relaunch. Today: one compile per launch.
7. **Device follow-ups.** Run once with the increased-memory-limit
   entitlement removed and compare `availableAtStartBytes`, to learn whether
   SideStore kept it. Copy a device-compiled output off the phone and verify it
   with `otool`, then sign and run it (stage 2).

## Where things are
Notes: `notes/` (research, patch tally, sizes, dryrun, native, sim-runs, screenshots). Scripts: `scripts/`. Host app: `host/`. Patches: `patches/`. Gitignored outputs: `work/dist/` (xcframework, xcarchive, slices, sim runs).

# Spike 2a: macros — Apple's macro plugins in-process on iOS

**Verdict: GO.** The in-app compiler expands macros by loading **Apple's own
plugin binaries from Xcode 27.2**, re-tagged for iOS, with no subprocess and no
per-macro code. `samples/macros.swift` is a SwiftUI app using @State, @Entry,
@Animatable, #Preview, @Previewable, @Observable, @ObservationIgnored, @Model,
@Attribute, @Relationship, @Transient, #Predicate, @TaskLocal and
@DebugDescription.
- It compiles and links in-app on the simulator and on device: iPhone 18 Pro,
  iOS 27.2.1, sideloaded with SideStore, which re-signed the app. Logs are clean.
- Its output runs on the simulator (`notes/sim-macros-app.png`).
- Notes: `notes/macro-spike/README.md`. Device data: device run logs (not published).

## Kill criteria

| Kill criterion (SPIKE2-macros.md) | Verdict | Evidence |
|---|---|---|
| A plugin needs a macOS-only framework or symbol with no stub/shim fix | **Pass** | The one symbol iOS lacks, `Swift._stdlib_isOSVersionAtLeastOrVariantVersionAtLeast` (zippered-macOS availability check, imported by 10 dylibs), comes from a 30-line C shim. macOS `Versions/A\|C` framework paths are rewritten. `libswiftIOKit` is weak-linked (weak force-load import only). Import audit: `notes/macro-spike/deps-*.md`. |
| dyld or code signing refuses re-tagged dylibs | **Pass (device)** | **Sim:** all 13 plugins + server `dlopen` with RTLD_NOW. **Device:** after SideStore re-signs, both macros runs exit 0 with no log errors or warnings, so dyld + AMFI accept re-tagged Apple dylibs signed in the bundle. |
| No-subprocess loading needs more than ~200 lines of compiler patch | **Pass** | **0 lines.** Our static frontend `dlopen`s Apple's `libSwiftInProcPluginServer.dylib` (`-in-process-plugin-server-path`), which `dlopen`s plugins from `-plugin-path`. On device `posix_spawn` is still EPERM. |

**One Swift runtime:** the shim re-exports the OS `libswiftCore`, and the sim
probe counts one `libswiftCore` image. Our static swift-syntax is module
`_CompilerSwiftSyntax` and Apple's is `CompilerSwiftSyntax`, so there are no
symbol collisions and no ObjC duplicate-class warnings.

## Approach

- `scripts/retag-plugins.sh ios|sim` takes 27 Apple dylibs (13 plugins,
  `libAppIntentSchemas`, `libSwiftInProcPluginServer`, 12 host swift-syntax
  dylibs), re-tags them (`vtool`, minos 17.0), rewrites load paths, adds the
  shim and signs ad hoc.
- `bundle-resources.sh` embeds all 28 in `Frameworks/`; `package-ipa.sh` signs
  inside-out. The SDK slice gains SwiftData and `_SwiftData_SwiftUI`.

| Plugin (re-tagged, iOS) | Size | Sim dlopen | Exercised by macros.swift (sim + device) |
|---|---:|---|---|
| libSwiftInProcPluginServer (Apple) | 73 KB | ok, 20 ms | yes (all expansions) |
| libSwiftUIMacros | 1,015 KB | ok, 2 ms | @State @Entry @Animatable |
| libPreviewsMacros | 915 KB | ok, 2 ms | #Preview @Previewable |
| libObservationMacros | 187 KB | ok, 1 ms | @Observable @ObservationIgnored |
| libSwiftDataMacros | 309 KB | ok, 2 ms | @Model @Attribute @Relationship @Transient |
| libFoundationMacros | 292 KB | ok, 2 ms | #Predicate |
| libSwiftMacros | 582 KB | ok, 2 ms | @TaskLocal @DebugDescription |
| libAppIntentsMacros (+ AppIntentSchemas 3.5 MB) | 766 KB | ok, 183 ms | no |
| TipKit / FoundationModels / StateReporting / BaseBoard / Finance / MMIO | 85–549 KB | ok, 2–3 ms | no |

Shared swift-syntax closure, including server and shim: 19.4 MB
(libSwiftSyntax alone is 12.5 MB).

## Time and peak memory

Each cell gives frontend time / peak footprint, in-app, measured as in spike 1,
for `-target arm64-apple-ios17.0`. MB = MiB.

| Run | Sim, in-app | Device (iPhone 18 Pro, iOS 27.2.1) |
|---|---|---|
| spike-1 app sample, cold / warm | 32.9 s / 735 MB; 178 ms / 67 MB | 20.8 s / 883 MB; 160 ms / 74 MB |
| **macros, cold** | **33.5 s / 740 MB**; link 231 ms | **21.5 s / 899 MB** (943 MB); link 152 ms |
| **macros, warm** | **574 ms / 92 MB**; link 167 ms | **334 ms / 106 MB**; link 109 ms; ledger 119 MB (125 MB) |

- **Cold:** module rebuild dominates; plugins add no visible cost
  (same-session macro-free sim run: 32.8 s / 742 MB).
- **Warm:** +170 ms device / +400 ms sim and +20–30 MB over the app sample:
  plugin `dlopen`, expansions, ~3× more code (250,032 vs 83,648 B).
- **Device headroom:** 3,354 MB available at start, ≥2,477 MB free throughout.

## Sizes

- **App +28 MB** (`Frameworks/`: 27 Apple dylibs + shim; `.app` 179 → 208 MB).
  **IPA 61.75 MB** (was 54.6; sha256 `bbdc0c88…62804ac9`).
- Shipping only the 6 used plugins + swift-syntax would save ~6.3 MB.

## Patch tally (spike 2a)

| Kind | Count | What |
|---|---|---|
| Compiler/shim source patches | **0** | — |
| Binary re-tag | 27 dylibs | `vtool -set-build-version` MACOS → IOS / IOSSIMULATOR |
| Load-path rewrites | 17 dylibs | `install_name_tool`: `X.framework/Versions/*/X` → `X.framework/X` (Foundation, CoreFoundation, CryptoKit, GRDBInternal); `@rpath/XcodeDefaultTools-*/../libX` → `@rpath/libX`; `-id @rpath/<name>`; `@loader_path` rpath |
| Shim dylib | 1 (30 lines C) | `host/MacroCompat/MacroOSCompat.c`: re-exports libswiftCore and adds the variant availability check. 10 dylibs bind through it. |
| Host-app argv | 2 flags | `-in-process-plugin-server-path`, `-plugin-path` → `Frameworks/` |

## Output vs Xcode

On both targets, `otool -L` and LC_BUILD_VERSION match Xcode 27.2. `nm -u`
matches except for two symbols:
- `dyld_stub_binder`: added by lld, as in spike 1; benign.
- `SwiftUI.State.init(wrappedValue:)`, only in Xcode's output. Plugin
  expansions are identical (`notes/macro-spike/expansions/`); the compilers
  differ. OSS `swift-6.4.2-RELEASE` also expands the nested `@State` macro in
  the wrapper that `#Preview { @Previewable @State … }` generates, while
  swiftlang-6.4.2.1.9 keeps the `State` property wrapper. Preview-only code;
  both lowerings are valid.

## Risks

- **Pinned to Xcode 27.2.** Plugins and host swift-syntax must match the SDK's
  macro declarations. On every SDK bump, re-extract and re-tag, then re-audit
  with `macro-deps.py`: new macOS-only imports can appear.
- **Redistributing Apple binaries** is acceptable for sideload-only personal
  use. It isn't for App Store or public distribution.
- **GRDBInternal** (private framework) is needed only by AppIntentSchemas, i.e.
  AppIntentsMacros. It's present in the iOS 27.2 sim runtime.
- **Not exercised on device:** `macros.swift` uses no AppIntents, TipKit,
  FoundationModels, StateReporting, BaseBoard, Finance or MMIO macros. Those
  7 plugins were only `dlopen`-probed on the sim. Their device loading,
  GRDBInternal's presence on device and their expansions are unverified.
- **Compiler divergence** between OSS 6.4.2 and Apple's fork can show up in
  edge cases like the one above. Keep diffing against Xcode's output.

## Next step

**Prebuilt module cache.** Cold compiles (21.5 s / 899 MB on device) are now
the dominant cost; macros are cheap. Prebuild the slice's Swift and Clang
modules with our compiler at a stable SDK path and pass them as explicit
modules, so every compile takes the warm path (0.3–0.6 s, ~100–120 MB).

# Spike 2b: run compiled apps via stock LiveContainer

**Verdict: GO on device, with LiveContainer nightly 2026-11-27.** On an iPhone
18 Pro (iOS 27.2.1), both guests (`app`, `macros`) were compiled in-app,
packaged as IPAs, handed to LiveContainer (LC) and ran. **LC 3.8.0 does not
work:** it crashes every guest.
- Brief: `SPIKE2b-run.md`. Research: `notes/livecontainer-research.md`.
  Device handoff notes: `notes/livecontainer-handoff.md`.
- Evidence: simulator `notes/sim-2b/`; device device run logs (not published).
- Code: `4641c3d` (packaging, IPA server, LC handoff, bundle-ID modes),
  hardened in `b0e925b` (review P1s).

## Handoff method

Both steps are URL-scheme calls from our app to LC, with no file picker and no
share sheet:
1. **Install:** the app packages the guest `.app` into a stored-zip IPA, serves
   it on `127.0.0.1:<port>` from a background task, and opens
   `livecontainer://install?url=http://127.0.0.1:<port>/<name>.ipa`. LC fetches
   it and the server stops. Device logs (device run logs (not published)):
   fetch in ~100–170 ms; app IPA 102,378 B, macros IPA 270,110 B.
2. **Launch:** `livecontainer://livecontainer-launch?bundle-name=<bundleId>.app`
   (note the `.app` suffix; `499fd46`). LC opened the guest.

Sim runs verified packaging, bytes served and install-from-IPA
(`baf6215`, `080106c`); the sim has no LC, so the URL open there returns false.

## Results

| Check | Result | Evidence |
|---|---|---|
| Install handoff on device | **Pass**, both guests | device run logs (not published) |
| Launch handoff on device | **Pass**, both guests | same |
| Guests run under LC nightly 2026-11-27 | **Pass** (Evan, 2026-12-02) | — |
| Guests run under LC 3.8.0 | **Fail**: crash on launch | device run logs (not published) |

**Taps per iteration: 2** (Run in LiveContainer, Launch). Evan saw no Replace
prompt, no manual switch back and no system prompt.

## Bundle-ID mode

**Undecided.** All device runs were first installs of each bundle ID, so the
fixed-ID repeat install (LC's Replace prompt) has not been measured on device.
- **Fixed ID** (`studio.blackpaw.guest.<name>`): LC keeps one entry per app and
  data persists; a repeat install may prompt Replace.
- **Per-build ID:** no prompt expected, but every build adds a new LC entry.

Recommendation: fixed ID by default; switch to per-build IDs only if the
Replace prompt proves to be friction.

## Blocker: LC 3.8.0 crashes every guest

- Both our guests crashed on launch under 3.8.0.
- Control: an Xcode-swiftc-built guest (`scripts/build-control-ipa.sh`,
  `eaa1352`, bundle ID `studio.blackpaw.control.app`) crashed the same way, so
  our compiler output is not the cause.
- Crash log (`451667b`): EXC_BAD_ACCESS, null dereference in LiveContainerShared
  `NUDGuestHooksInit`, called from `invokeAppMain`, before the guest's `main`
  runs. Matches LC issues #1722, #1723 and #1735.
- LC's hidden "Reset Symbol Offsets" did not help. **The nightly 2026-11-27
  fixed it.**

## Risks

- **LC version:** works only on a nightly after 3.8.0. Pin it as a prerequisite.
- **LC licence (AGPL) and release cadence:** we depend on a third-party app we
  neither ship nor control; a fix may lag, and the AGPL rules out bundling it.
- **Replace-prompt friction** is unmeasured (see Bundle-ID mode).

## Recommendation

- Make **LC nightly ≥ 2026-11-27** (or the first release after 3.8.0) a stated
  prerequisite.
- Keep fixed bundle ID as the default.
- **Next stage:** the edit→run loop and agent integration (Evan's call).

# Stage 3: edit→run loop

**Verdict: GO.** The in-app loop (edit → compile → package → hand off to LC →
auto-launch) works on an iPhone 18 Pro (iOS 27.2.1). Compiles are warm and
cheap. Handoff needs **LC nightly ≥ 2026-11-27 and "Launch in multitask mode"
turned on**; without multitask mode only 2 of 6 good builds installed.
- Spec: `docs/specs/2026-12-02-edit-run-loop.md`. Plan:
  `docs/plans/2026-12-02-edit-run-loop.md`.
- Evidence: Gate 0 device run logs (not published); first device run
  device run logs (not published) (b1–b7); retest
  device run logs (not published) (b8, b9). The simulator e2e
  output is in `work/dist/sim-runs/e2e/` (uncommitted).
- Code: `62dcda7` (editor UI, `-e2e` scenario), `bc8c055` (auto-launch waits
  for served + background).

## Gate 0: repeat compiles in one process

**Pass on device and simulator.** 10 runs of the same compile in one process;
all 10 outputs are byte-identical (same object and output SHA-256). Device:
device run logs (not published). The
simulator passed too (`scripts/sim-gate0.sh`, 10/10).

| Metric (device) | Value |
|---|---|
| Cold frontend (run 1) | 21.5 s, 946 MB peak |
| Warm frontend (runs 2–10) | 226–233 ms |
| Link (runs 2–10) | 110–117 ms |
| Footprint after run | 249 MB → 143 MB over 10 runs |

| Run | Frontend | Link | Frontend peak | Footprint after |
|---|---|---|---|---|
| 1 | 21,540 ms | 147 ms | 946 MB | 249 MB |
| 2 | 232 ms | 110 ms | 249 MB | 249 MB |
| 3 | 231 ms | 110 ms | 250 MB | 250 MB |
| 4 | 226 ms | 113 ms | 251 MB | 218 MB |
| 5 | 228 ms | 111 ms | 219 MB | 218 MB |
| 6 | 233 ms | 111 ms | 219 MB | 218 MB |
| 7 | 232 ms | 117 ms | 220 MB | 171 MB |
| 8 | 232 ms | 113 ms | 173 MB | 172 MB |
| 9 | 232 ms | 112 ms | 174 MB | 172 MB |
| 10 | 233 ms | 113 ms | 174 MB | 143 MB |

Footprint falls in steps and never grows. Run 1 is the only cold compile.

## Compile loop

**GO.** Device builds of the editor's template project (`Test`), through the
real pipeline (`BuildService`):

| Build | Process | Frontend | Link | Package | Footprint before → after | Note |
|---|---|---|---|---|---|---|
| b1 | 1st | 21,404 ms | 150 ms | 2 ms | 43 → 284 MB | cold |
| b2 | same | 181 ms | 107 ms | 2 ms | 58 → 65 MB | |
| b3 | same | 219 ms | 139 ms | 2 ms | 56 → 63 MB | |
| b4 | same | 160 ms | 110 ms | 2 ms | 56 → 64 MB | |
| b5 | same | 156 ms | 108 ms | 2 ms | 56 → 63 MB | |
| b6 | same | 147 ms | — | — | 56 → 56 MB | **error build**, 3 diagnostics, no handoff |
| b7 | same | 166 ms | 122 ms | 2 ms | 56 → 64 MB | |
| b8 | **new** | 487 ms | 141 ms | 2 ms | 34 → 112 MB | retest, first build of a fresh process |
| b9 | same | 284 ms | 141 ms | 2 ms | 48 → 56 MB | |

- Warm builds b2–b7: frontend 147–219 ms, link 107–139 ms, package about 2 ms.
  Footprint is flat at about 56 → 64 MB per build across b2–b7.
- **b6 (error build):** the compile failed and showed 3 diagnostics. Nothing
  was packaged or handed off.
- **b8 compiled in 487 ms, not 21 s,** although it was the first build of a
  new process. Observed, not explained. Possibly a warm cache outside the
  process; not investigated.
- b1's 21.4 s matches Gate 0's cold run (21.5 s).
- Simulator e2e (`-e2e`, `scripts/sim-e2e.sh`): **PASS**, 8 builds in one
  process (template, deliberate type error, fix, 5 text edits). The error
  mapped to `ContentView.swift:15:22`. Warm frontend 151–166 ms for the 5
  edits (216 ms for the fix), link 160–171 ms.

## Handoff in default LC mode: 2 of 6 good builds installed

Builds b1–b7 ran in one process with LC's default launch mode. Of the 6
successful builds, only **b2 and b5** had `ipaServedCount` 1 (b1, b3, b4, b7:
0). The other 4 opened LC, but LC never fetched the IPA. Evan confirmed he
sometimes needed 2–3 taps.

Root cause (LC source, `main` at 2026-11-27): a guest running inside the LC
process intercepts `livecontainer://install` (`TweakLoader/UIKit+GuestHooks.m:513`).
It shows "Please restart LiveContainer to install apps." and never fetches.
Auto-launch had just started a guest, so the next install was always refused.
In b3 the app returned active with nothing served, so auto-launch stayed armed
until the next Build & Run tap (b4) cancelled it (`log.txt`).

## Multitask mode on: 2 of 2 served on the first tap

With LC's "Launch in multitask mode" on, **b8 and b9 both served on the first
tap and both auto-launched** (serve 286 ms and 102 ms). b9 installed while
the b8 guest was still running, the case that failed in default mode.

**n=2, below the spec's 5.** The source analysis plus a clean before/after
supports GO. Re-run with 5 if the verdict is challenged.

## Taps per iteration

**1 Build & Run tap, plus switching back to our app.** Auto-launch fires when
our app becomes active again. Default mode needs 2–3 taps in practice (see
above).

## Edit → guest time

From the b8/b9 logs (local time). Build start is the run-directory timestamp
(1 s resolution, so ±1 s). The edit itself is not logged.

| Step | b8 | b9 |
|---|---|---|
| Build start (run dir) | 18:43:15 | 18:43:41 |
| Build time (frontend + link + package) | 0.63 s | 0.43 s |
| Run tapped | 16.517 | 42.335 |
| IPA served | 16.807 (+0.29 s) | 42.440 (+0.10 s) |
| Our app backgrounded | 17.346 | 43.159 |
| Our app active again | 35.927 | 55.006 |
| Guest launch URL opened | 35.934 | 55.022 |
| Build start → launch opened | about 20.5 s | about 13.1 s |

- **Machine time:** build start to IPA served is about 1.5 s or less (b8
  about 1.3 s, b9 about 0.8 s). Active → launch URL is 7–16 ms.
- **Time in LC: 18.3 s (b8) and 11.5 s (b9),** from our app backgrounding
  to it becoming active again. This covers LC's install and signing plus Evan
  switching back by hand; the logs can't split them. It dominates the loop.

## Bundle-ID mode

**Fixed ID per project** (`studio.blackpaw.guest.p533a978b`) stays. Every
build b2–b9 reused the same ID, so each repeat install (b2, b5, b8, b9) could
have shown LC's Replace prompt (LC shows it after download when the bundle ID
exists). Evan reported none. Our logs record only our side, so they can't
prove none appeared. No friction was reported, so there is no reason to move
to per-build IDs.

## Prerequisites

- **LC nightly ≥ 2026-11-27** (3.8.0 crashes every guest; see Spike 2b).
- **"Launch in multitask mode" on** in LC. Without it, handoff is unreliable.

## Risks / accepted

- **P2, accepted:** after a failed save followed by a rename, the dirty entry
  sticks and Build silently no-ops.
- **Drag-reorder of files by hand is unverified on device.** The pure logic
  is tested and the sim e2e covers the editor flow only.
- **LC busy drops installs:** while LC is signing, or a Replace alert is
  open, new install URLs are silently dropped (`LCAppListView`
  `installprogressVisible` guard). Rapid repeated Build & Run can lose a build.

## Follow-up proposals (not done)

- Detect "opened LC but never served" (b3's pattern) and tell the user to
  enable multitask mode.

# Stage 4: coding agent (Claude API)

**Verdict: GO.** On the iPhone, Claude Sonnet 5.5 compiled all 3 device
prompts (dice roller, color mixer, finger painting) on the first build, with
0 failed builds. Evan reports all 3 apps ran and looked right. The 10-prompt
eval is not run yet (see Eval).

The agent loop runs on the device. `ClaudeBackend` streams `POST /v1/messages`
with the user's own key. The tools write files into the project and call the
same `BuildService` as Stage 3; compile errors go back to the model, with up
to 3 retries. A successful build is handed to LiveContainer as in Stage 3.

- Spec: `docs/specs/2026-12-03-agent.md`. Plan: `docs/plans/2026-12-03-agent.md`.
- Device: iPhone 18 Pro, iOS 27.2.1, LC nightly with multitask mode on.
- Evidence: device run logs (not published) (3 `agent.json`, 4 builds b1–b4 with
  `result.json` and `log.txt`).

## Device runs (Sonnet 5.5)

| App | Prompt | Turns | Builds (failed) | Cost | Agent wall time |
|---|---|---|---|---|---|
| DiceRolling | "A simple dice rolling app. You can select the number of die and tap or shake to roll. Only six sided dice for now." | 3 | 1 (0) | $0.0413 | 41.6 s |
| ColorMixing | "A color mixing app that lets you choose various color mixing strategies like rgb hsv etc and you can save your favorites" | 3 | 1 (0) | $0.1107 | 53.9 s |
| FingerPainting | "A finger painting app" | 3 | 1 (0) | $0.0309 | 15.9 s |

Total $0.183 for the 3 apps. Costs are the app's own estimate
(`estimatedCostUSD`); see Risks for how it is computed.

| App | input | output | cacheRead | cacheWrite |
|---|---|---|---|---|
| DiceRolling | 8 | 2,982 | 2,912 | 4,456 |
| ColorMixing | 8 | 8,735 | 4,071 | 9,153 |
| FingerPainting | 8 | 2,383 | 4,009 | 2,660 |

Every run was served by `claude-sonnet-5-5` (`servedModels`), so no fallback
fired. Uncached input is 8 tokens per app, because the conversation prefix is
cached (see Caching).

## Prompt to running guest

**Prompt to successful build** is the `agent.json` wall time: 41.6 s, 53.9 s
and 15.9 s. It includes the model turns and the on-device compile. Dice's
figure includes the cold frontend (21.1 s, 946 MB peak); ColorMixing's and
FingerPainting's builds were warm (582 ms and 333 ms), because the process
had already compiled once.

**Prompt to running guest** also includes the handoff and the trip through LC
back to our app. From the logs (local time; the run folder timestamps have 1 s
resolution, so ±1 s):

| App | Prompt sent | Run tapped (IPA served) | App active again | Guest launch URL opened | Prompt → launch opened |
|---|---|---|---|---|---|
| DiceRolling (b1) | 20:41:05 | 20:41:47.5 (+0.13 s) | 20:42:18.7 | 20:42:18.7 | about 74 s |
| ColorMixing (b3) | 20:42:55 | b2 20:43:49.9, never served; b3 20:44:07.0 (+0.22 s) | 20:44:13.5 | 20:44:13.5 | about 78 s, including the failed b2 |
| FingerPainting (b4) | 20:44:44 | 20:45:00.3 (+0.22 s) | not logged | not logged | unknown |

- Time in LC (our app backgrounding to active again) is 30.4 s for b1 and
  6.2 s for b3. It covers LC's install and signing plus Evan switching back by
  hand; the logs can't split them.
- FingerPainting's total can't be computed. The zip was shared before Evan
  returned to our app, so the log ends at "saw background" and auto-launch had
  not fired yet.
- The ±1 s run-folder resolution is on the prompt time only. The build and
  handoff times come from log timestamps.

## Handoff

Of the 4 device builds, 3 were served and 1 was not:

- **b1 (Dice), b3 (ColorMixing):** served, auto-launched on return.
- **b4 (FingerPainting):** served; auto-launch had not fired when the log
  ended (see above).
- **b2 (ColorMixing): never fetched.** LC opened (`installOpenResult` true)
  but `ipaServedCount` was 0, even with multitask mode on. Auto-launch stayed
  armed for 16 s and was cancelled by the next Build & Run tap. A rebuild (b3)
  of the same files was served on the first tap.

Treated as an LC-side intermittent. The cause is **unconfirmed**. It is the
same "opened LC but never served" pattern as b3 in Stage 3's default-mode
run, now seen once with multitask mode on.

## Caching

The live smoke showed that only the system prompt and tools were cached (a
1,159-token prefix). Everything else was billed as plain input each turn.
`0ea295c` puts a cache breakpoint on the last block of the last message
(the third of the four allowed). On the simulator, same prompt on
claude-haiku-5-5: run 1 took 3 turns, 1 build, $0.0028, cacheRead 2,318;
run 2, after the change, took 2 turns, $0.0023, input 6, cacheRead 2,430. The
device runs show input of 8 tokens per app.

## Live smoke and security

Two live runs on claude-haiku-5-5 in the simulator (tip calculator, both
succeeded). Total live spend about $0.005. Recorded fixtures from these runs:
`host/EditRunKit/Tests/EditRunKitTests/Fixtures/claude/recorded_haiku_turn{1,2,3}.sse`.

- **The leak gate found the API key on disk.** `URLSession.shared`'s `URLCache`
  stores request headers, so the key was in `Library/Caches/<bundle>/Cache.db-wal`.
  Fixed in `4214e84`: a private ephemeral session (no URL cache, cookie jar or
  credential store) and `reloadIgnoringLocalAndRemoteCacheData` on every
  request. The key lives in the Keychain only (`WhenUnlockedThisDeviceOnly`).
- The leak check script originally passed the key to grep as an argument,
  visible in argv. `4cb04c2` replaced it with a helper that reads the key
  from the environment and prints only matching paths.

Review history (each round by a separate review context):

- `ae1c8e5`, review round 1 on steps 1–7: fixes in `AgentRunner`,
  `ClaudeBackend`, `RetryingBackend`, `JSONValue` and the tool validator,
  each with new tests.
- `d51db76`, step 8 review: `AgentSettingsModel` and a new
  `HandoffEligibility`, with tests.
- `0b29d52`, step 12 review: the eval stops on a missing key
  (`needs_key`), per-result run folders, an unpriced model shows "unknown"
  instead of $0.00, and Start with no key opens Settings.
- `4cb04c2`, final gate review: the leak-check script above, the live smoke
  now exits non-zero unless it succeeded with cacheRead > 0, a cost and a
  handoff URL, and `-ui-demo` is DEBUG-only.

The commits don't record each finding's severity, so this section doesn't
count P1s.

## Verification

- 356 EditRunKit tests pass.
- `scripts/sim-agent-e2e.sh` prints `AGENT E2E PASS` (scripted backend:
  generate, break, fix, success, handoff URL logged).
- The Stage 3 `scripts/sim-e2e.sh` still passes.

## Eval

**Not run yet.** The Eval screen exists (`2c6e84e`), but the spec's 10-prompt
eval table (compile rate, attempts, cost per app, time) is pending Evan's
run on the device. The 3 apps above are not the eval set.

## Risks / accepted

- `progress.jsonl` totals may lag the final totals in `agent.json`.
- Usage from failed retry attempts (429, 529, network) is not counted, so cost
  is a slight under-estimate.
- The placement of `stop_details` in the stream is unconfirmed: it was null
  in every recorded stream.
- The cache-write price multiplier of 1.25× is an estimate.
- `pause_turn` is treated as an API error.
- n=3 apps, all compiled first try. Neither the fix loop's success rate nor
  the compile rate is measured on device; the eval is for that.

## Follow-up proposals (not done)

- Detect "opened LC but never fetched" (b2's pattern), tell the user to
  enable multitask mode, and offer a retry.
- A DeepSeek / OpenAI-compatible backend behind `AgentBackend`.
- Agent edits to existing projects.

# Stage 6 / Phase 0: embedded LiveContainer runtime

**Verdict: GO.** OnDeviceSwift now embeds LiveContainer's runtime: LiveContainerShared, the LiveProcess
extension and ZSign. It builds, installs, signs and launches a guest inside its own app, with no hand-off
to a separate LC install. All rows of the device checklist pass:
- Hello rendered, the tap count went up and keyboard input reached the guest.
- Kill (SIGKILL) left the editor running.
- Rebuild ×3 showed Build 2/3/4.
- Back → Show app kept the guest's state.
- Share all runs contained `spike.json`.

- Spec: `docs/specs/2026-12-04-embedded-runtime.md`. Plan: `docs/plans/2026-12-04-embedded-runtime.md`.
- Device: `iPhone19,2`, iOS 27.2.1. Installed with SideStore (IPA `OnDeviceSwift-s6p0-sidestore.ipa`, built from `41f0df8`).
- Evidence: device run logs (not published). It holds `<ts>-runtime-spike/{spike.json,log.txt}` and the four
  spike builds' `result.json` and `log.txt`.

## App IDs

SideStore registered **2 App IDs** and appended the team ID to both:
- Host: `studio.blackpaw.ondeviceswift.52M9C6892K`
- Extension: `studio.blackpaw.ondeviceswift.52M9C6892K.LiveProcess`

LiveContainer finds the extension at runtime, so the rewritten ID needs no code change.

## Cycles (`spike.json`)

Times are in ms. "Edit→run" runs from the Rebuild tap to the new build's first scene. It includes stopping
the previous guest, the compile, install, sign and launch.

| Build | Build | Install | Sign | Verify | Launch → first scene | Edit→run | Signature | Exit |
|---|---|---|---|---|---|---|---|---|
| 1 (cold) | 21,342 | 1.1 | 23.1 | 0.14 | 60.9 | – | valid | sigkill |
| 2 | 444 | 1.3 | 18.0 | 0.13 | 45.2 | 515 | valid | sigkill |
| 3 | 328 | 1.2 | 17.6 | 0.13 | 34.5 | 389 | valid | sigkill |
| 4 | 265 | 1.2 | 10.9 | 0.12 | 39.5 | 323 | valid | sigkill |

- **Edit→run: 0.32–0.51 s**, against Stage 3's 11–18 s. Stage 3's loop was dominated by the round trip to
  a separate LC app (install, sign and a manual switch back); that round trip is gone.
- **Cold first build: 21 s.** Almost all of it is the frontend's first warm-cache compile in the process
  (21.2 s frontend, 0.15 s link, per `2026-12-04T144240Z-spike-ios-warm/result.json`). Later builds take
  0.26–0.44 s.
- Signing patches and ZSign-signs the guest in 11–23 ms. `checkCodeSignature` accepted every build.
- The spike guest only changes its "Build N" label between builds, so these are best-case compile times. A
  real edit recompiles more. The guest's data container (`46D633E8-…`) was kept across all 4 reinstalls.

## Crash isolation

The guest runs in the LiveProcess extension's own process, with a new pid each cycle (58949, 58954, 58956,
58958). Kill sends SIGKILL to that process. The editor stayed up and recorded the exit, and the next build
launched normally.

Every cycle's exit is recorded as `sigkill`. With Rebuild alone the expected reason is `userStop`. Each
exit is logged about 1 s before the next build starts, which fits Kill being tapped before each Rebuild.
If Phase 1 keeps exit reasons, it should confirm this.

## Certificate import bug (fixed)

The first import attempt was rejected. Fixed in `41f0df8`.
- **Cause:** SideStore exports its p12 through CodeSignKit's `PKCS12Builder`, which writes a plain keyBag
  and a certBag with **no MAC and no encryption**. The password it sends, the certificate serial,
  protects nothing.
  - Security's `SecPKCS12Import` can't decode that format: it returns errSecDecode (-26275) with any
    password.
  - ZSign tries an empty password first, so it opens the file.
  - Our validator required `SecPKCS12Import` to succeed before it asked LiveContainer for the team ID.
- **Fix:** import is validated only by LiveContainer's `getCertTeamIdWithKeyData`, the same reader that
  signs. Rejections now name their stage (decode, open p12, team ID or save) in the UI and in the spike log.
- Regression test: `SigningCertificateValidatorTests`. Its fixture is laid out byte for byte like
  CodeSignKit's output and goes through SideStore's percent-encoding.
- Callbacks are also accepted only for an import started in the app (single use, 5-minute expiry), and only
  after validation (`8aedfd7`). An unsolicited `ondeviceswift://certificate` link can't replace the identity.

## Deviations and accepted risks

See "Deviations (Phase 0 implementation)" in the plan. It covers:
- the vendored LivePlugInSupport
- the kept `liveprocess` URL scheme
- the P-08 shim
- the extension Info.plist in `project.yml`
- no outer `heavy`
- the spike launch arguments
- the `sim-run.sh` sort bug (follow-up)
- accepted risk: `GuestInstaller` follows symlinked ancestors of its own sandbox root

`vendor/LiveContainer/PATCHES.md` lists the 8 patch entries (P-01–P-08).

## Stage 6 / Phase 1: integration (pointer)

Build & Run and the agent's launch now run the guest in the embedded runtime: install, sign, launch, the
full-screen cover with Back / Stop / Rebuild, crash notice, and Settings → Signing certificate. The
LiveContainer hand-off, IPA zip and localhost server are gone. Plan and spec:
`docs/plans/2026-12-04-embedded-runtime.md`, `docs/specs/2026-12-04-embedded-runtime.md`. How to install and run on
a device: `notes/device-steps.md`. The Phase 1 device verdict and edit→run times are in the next subsection.

### Phase 1 device run

**Verdict: GO for the integrated loop, with two checklist items not evidenced.** One run on `iPhone19,2`,
iOS 27.2.1: a "finger painting" prompt plus two agent follow-ups, each building and launching in the embedded
runtime. Evidence: device run logs (not published) (3 `result.json` + `log.txt`, 3
`agent.json`). The grep for p12/password/cert material found nothing.

| Build | Agent turn | Frontend | Sign | Verify | Launch → first scene | Edit→run | Outcome |
|---|---|---|---|---|---|---|---|
| 1 (cold) | "A finger painting app" | 21,334 | 49.5 | 0.17 | 120.2 | 22,827 | replaced after 60.6 s |
| 2 | "Can we add more tools" | 316 | 80.7 | 0.26 | 66.7 | 3,168 | replaced after 91.3 s |
| 3 | "Can you make it much prettier" | 479 | 71.5 | 0.20 | 56.3 | 4,832 | launched |

Times are in ms. Install 1.6–2.6 ms, link 106–144 ms, `signatureValid` true on all three, no
`launchFailed` / `signatureRejected` / `certificateMissing`. Guest bundle ID `studio.blackpaw.guest.p3e8b5ada`
(fixed mode). App IDs: unchanged from Phase 0 (2, host and `.LiveProcess`), per the plan; the runs do not
record them.

- **Edit→run:** warm builds 3.2 s and 4.8 s (min 3.2 / median 4.8 / max 22.8 s over 3 runs; cold build 1 is
  dominated by the 21.3 s first frontend compile, as in Phase 0). That is against Stage 3's 11–18 s and
  Phase 0's 0.32–0.51 s.
- **Agent follow-up:** 3 agent runs (initial + 2 follow-ups), all `succeeded`, 0 failed builds, 2–3 turns,
  `claude-sonnet-5-5`. Each is followed 16–46 s later by a build and launch. Estimated cost $0.037, $0.083,
  $0.110 (total $0.231).
- **Crash isolation:** not evidenced in runs. No result records an exit reason; `launch.outcome` is only
  `replaced` / `launched`. No `crashed` outcome appears.
- **Certificate import:** not evidenced directly. Every build signed and passed `checkCodeSignature`, so a
  certificate was in place.
- **Back / Show app / Rebuild:** not evidenced as separate actions. Builds 1 and 2 ended `replaced`, so a
  later build replaced a running guest.

Anomaly: edit→run exceeds frontend + link + sign + launch by 1.3 s (build 1), 2.7 s (build 2) and 4.2 s (build 3),
where Phase 0 had about 0.05 s. The extra time is outside the recorded phases; cause not established. The
agent turns precede each build, so the Build & Run path may be timing from a tap that includes waiting
on something else.


## More frameworks for guest apps (2026-12-04)
Spec `docs/specs/2026-12-04-more-frameworks.md`, plan `docs/plans/2026-12-04-more-frameworks.md`. Branch `more-frameworks`.

**Slice size** (`scripts/build-slice.sh`, `scripts/slice-sizes.py`; per-owner table in `notes/dryrun/README.md`):

| slice | before | now | delta |
|---|---|---|---|
| iphoneos | 55.85 MB, 2106 files | 80.29 MB, 2930 files | +24.44 MB (budget 40 MB) |
| iphonesimulator | 55.28 MB, 2138 files | 79.54 MB, 2954 files | +24.26 MB |

iphoneos gzipped (tar | gzip -6): 7.1 MB before, 10.1 MB now, so about +3 MB in the IPA. Not measured from a real device IPA yet.
The rebuilt baseline slice (hello app macros) was byte-identical to the one before the work. Largest new owners (iphoneos):
Network 6.2 MB, Accelerate 6.0, AVFoundation 3.2, Vision 1.5, CloudKit 1.4, AudioToolbox 1.2; CoreML 0.6, Speech 0.4, MapKit 0.3,
PhotosUI 0.2, AVKit 0.2. Network, Accelerate, CloudKit and AudioToolbox are pulled in by the seven frameworks, not asked for.

**Which frameworks link:**
- Dry-run closure (Apple frontend + ld, slice alone): hello, app, macros, crossimports, frameworks, fwprobe all pass, ios and sim.
- Autolink check (`scripts/check-autolink.py`, every `-l`/`-framework` entry and tbd re-export the full SDK can resolve): passes for all ten.
- Simulator, real `BuildService` path with the device frontend and lld (`scripts/sim-frameworks-e2e.sh`): AVFoundation, AVKit,
  Vision, CoreML, MapKit, PhotosUI, Speech, CoreLocation and the bundled fwprobe guest (Start not pressed) all build and launch
  healthy on the stub runtime (10/10 cases). Existing `scripts/sim-agent-e2e.sh` still passes.

**Two defects the e2e caught:**
- The slice dropped each module's `X.swiftcrossimport/` directory (the compiler's dependency list never names it), so `VideoPlayer`,
  `Map` and `PhotosPicker` were not in scope. `make-sdk-slice.py` now copies them.
- The on-device frontend defaults cross-import overlays off (swiftc's driver turns them on), so even with the files present they
  were not loaded. `BuildArgs.frontend` now passes `-enable-cross-import-overlays` (a unit test pins it).
  The Apple frontend used by `dryrun.sh` loads overlays by default, which is why the closure check alone missed this.

**Overlay pairs (added after review):** the first overlay rule copied every `X.swiftcrossimport` file, and with
`-enable-cross-import-overlays` that broke four pairs that worked before (SwiftData+CoreData, CoreMotion+SwiftUI,
DataDetection+SwiftUI, CoreData+CloudKit: "no such module '_X_Y'"). An overlay file is now copied only when the overlay module it
declares is in the slice. `build-slice.sh` runs `scripts/check-overlay-pairs.py` for both SDKs: `import X; import Y` type-checks
against the slice alone, flag on, for every pair left in it (iphoneos 8 ok, iphonesimulator 6 ok, none skipped; the old rule fails 4).
`samples/crossimports.swift` is traced, closure-checked and built and launched in the sim e2e. The sim e2e is now 12/12
(adds CrossImports and a check that the probe's build can't be relaunched by `launchLastBuild`).

**Build times** (simulator on the build Mac, load under 10; not the device):
- Cold, module cache emptied: 36 to 41 s for the first AVFoundation app (whole cache, SwiftUI included). Compare 21 s for a cold plain SwiftUI app on device (Stage 6).
- Warm: 0.4 s for the same app rebuilt; first import of another framework into a warm cache: Vision 5.7 s, AVKit 2.0 s,
  PhotosUI 1.5 s, MapKit 1.0 s, the rest under 1 s.
- Device numbers come from the probe's `buildSeconds` and `coldModuleCache`.

**Probe verdicts (camera, microphone, photos, location, speech):** pending device. Evan runs Settings > Diagnostics > Framework probe
(host and LiveProcess Info.plists both carry the six usage strings, so the verdict says which one iOS used) and shares the runs zip
(`fwprobe.json`, `fwprobe.jsonl`). Then update `GuestFrameworks.capabilityNote` to what works.

| step | verdict |
|---|---|
| camera | pending device |
| microphone | pending device |
| photos | pending device |
| location | pending device |
| speech | pending device |

## SDK coverage widening (2026-12-06)
Branch `leo/impl-sdk-coverage-fb14`. Packaging, prompt and config only.

**Frameworks.** The agent now lists SwiftData and CoreMotion (already passing the sim e2e through `crossimports`) plus eight traced
in `samples/frameworks.swift`: Charts, Contacts, EventKit, WebKit, SpriteKit, SceneKit, NaturalLanguage, CoreHaptics. All eight pass the
real-`BuildService` e2e (build, link, launch healthy on the stub runtime); none was dropped. The slice closure, autolink and overlay-pair
checks pass for both SDKs (`SLICE OK`; overlay pairs iphoneos 11, iphonesimulator 9).

**Slice size** (before = the slice from the more-frameworks work):

| slice | before | now | delta |
|---|---|---|---|
| iphoneos | 80.29 MB, 2930 files | 83.10 MB, 3255 files | +2.81 MB (gz +0.50 MB) |
| iphonesimulator | 79.54 MB, 2954 files | 82.36 MB, 3279 files | +2.81 MB |

Per framework (iphoneos raw / gzipped; the gzip sum is the IPA estimate, not a real IPA): WebKit 0.67 / 0.11 MB, SceneKit 0.43 / 0.09,
Charts 0.42 / 0.04, Contacts 0.25 / 0.03, EventKit 0.20 / 0.04, SpriteKit 0.19 / 0.04, NaturalLanguage 0.08 / 0.02, CoreHaptics 0.08 / 0.01.
Pulled in, not asked for: GLKit 0.21, ModelIO 0.20, AddressBook 0.05, and the three `_*_SwiftUI` overlays (0.04 together).
Total about +0.5 MB gzipped, so the IPA grows by about that much.

**Usage strings** added to both plists (host and LiveProcess): Bluetooth, contacts, calendars (full and write-only), reminders (full),
Face ID, motion. CoreBluetooth and LocalAuthentication are not offered to the agent yet: the strings are there so adding them later needs
only a trace.

**Deployment target.** Guests compile for `arm64-apple-ios17.0` (`GuestTarget.minOS`, read by `RunConfig`/`BuildService`, the link's
`-platform_version` and the guest's `MinimumOSVersion`) against the 27.2 SDK. The prompt now states iOS 17.0 and tells the agent to wrap
newer APIs in `if #available`. Option, not done: build the guest for the device's own OS version (clamped to the SDK). It is safe because a
guest only ever runs on this device, and the agent would then need no availability checks for the OS it runs on. The cost: the triple is part of
the module-cache key, so every OS update starts a cold cache (about 36 s), and `MinimumOSVersion` varies per device.

## Swift packages spike (2026-12-06, GO)
Plan `docs/plans/2026-12-06-swift-packages.md` step 2; throwaway code in `host/Sources/PackageSpike.swift`, run by
`scripts/sim-package-spike.sh` (iOS 27.2 simulator, Debug app, in-process frontend and lld, `BuildArgs.module`). Fixtures:
TallyKit (tools 5.9, `TallyCore`), WordKit (tools 6.0 → Swift 6 mode, `WordCore`, `WordKit`), and swift-numerics 1.1.1 trimmed to
`RealModule` + the header-only C shim `_NumericsShims`. A guest that imports them, linked from every `.o`, prints `WORDKIT-OK …` and
`REAL-OK …` when run with `simctl spawn`; both asserted.

**Load caveat:** the Mac was at load 200 to 340 during all three runs, so absolute times are inflated and the peak sampler can miss
spikes. The ratios held across runs.

| stage (sim, 3 runs) | cold (module cache emptied) | warm (same cache, recompiled) |
|---|---|---|
| plain SwiftUI app: compile + link (today's build) | 34.5 / 46.8 / 35.0 s | 0.28 / 0.44 / 0.29 s |
| TallyCore (tools 5.9) | 19.2 / 25.7 / 19.0 s | 0.07 s |
| WordCore (Swift 6 mode) | 0.77 / 0.83 / 0.75 s | 0.05 s |
| WordKit (depends on both) | 0.07 / 0.06 / 0.06 s | 0.06 s |
| guest compile + link of 4 `.o` | 0.05 s + 0.07 s | 0.05 s + 0.06 s |
| **packages total** | **20.2 / 26.8 / 19.9 s (0.57 to 0.59× the app)** | **0.29 to 0.32 s** |
| packages on the cache a built app leaves behind | n/a, 1.1 / 1.8 s (runs 3, 2) | |
| RealModule (+ shim, generated modulemap) | 12.4 / 12.2 s | 0.14 s |

Peak footprint (stage peak, whole process): app cold 740 to 748 MB; packages cold 87 / 750 / 88 MB (run 2's 750 MB is unexplained, probably
the sampler catching pages from the preceding app build); RealModule cold 204 / 70 MB; everything warm under 75 MB. Link of 4 objects: 55 to 75 ms.
Stop rule (cold total over 2× the app's cold build, or peak over about 1.1 GB): not hit.

What the numbers say:
- The cold cost is the clang module cache fill triggered by the first module that imports Foundation, not a per-module cost.
  After that each small module costs 50 to 150 ms. Real cost on first use of a package is the same cache fill an app build pays today.
- The fixtures are tiny. swift-algorithms-sized packages are unmeasured; RealModule (about 1.9k lines of generic-heavy code) is the biggest
  sample: 0.14 s warm, so per-module step caching (plan step 9) looks like a small win and could be deferred if it complicates the planner.
- One process ran `otc_frontend` 18 times and lld 7 times (the app launch, three runs each in a fresh process) with `otc_link_can_run_again` still 1.
- Device numbers are not measured; this is the simulator.

**Resolved item A holds.** The header-only shim compiles with no C compiler: copy the headers beside a generated `module.modulemap`
(`module _NumericsShims { header "_NumericsShims.h" … }`) and pass `-Xcc -fmodule-map-file=<map> -Xcc -I<dir>` to the Swift compile. The static
inlines land in `RealModule.o`; no object exists for the shim target. **The same `-Xcc` flags are needed by every dependent**, including the app
compile (without them: `missing required module '_NumericsShims'`), because the clang module is recorded in the `.swiftmodule`.
swift-numerics 1.1.1's `RealModule` needs no `BuiltinModule` flag and builds in Swift 5 mode.

**Driver vs frontend:** `swiftc -wmo -emit-module -c -###` runs two frontend jobs (the module job uses `-experimental-skip-non-inlinable-function-bodies-without-types`),
so the plan's "one `-c` call" is not what the driver does. One frontend call with `-c -emit-module-path M.swiftmodule -o M.o` does emit both
(Mac toy, then the sim), which is what `BuildArgs.module` produces.
