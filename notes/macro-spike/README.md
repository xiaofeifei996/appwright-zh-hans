# Spike 2a notes: Apple's macro plugins in-process on iOS

Status 2026-12-02: **simulator GO**. Device IPA built, not yet run (Evan).
Host load during runs: load average 15–60 (Dionysus shared), so cold times are upper bounds.

## Approach that worked (zero compiler/shim source patches)
1. Take Xcode 27.2's 13 platform plugins
   (`iPhoneOS.platform/Developer/usr/lib/swift/host/plugins/*.dylib`), plus
   `libAppIntentSchemas.dylib` (AppIntents dependency), Apple's
   `libSwiftInProcPluginServer.dylib`, and the `@rpath` closure of host
   swift-syntax dylibs (12). That's 27 Apple dylibs.
2. `scripts/retag-plugins.sh ios|sim` re-tags them (vtool), rewrites the
   macOS-only load paths (install_name_tool), adds `libMacroOSCompat.dylib`
   (30 lines of C) and signs them ad hoc → `work/dist/macro-plugins/<ios|sim>/`
   (28 dylibs). Details: `notes/patch-tally.md` § Spike 2a.
3. `scripts/bundle-resources.sh` copies them into `OnDeviceSwift.app/Frameworks/`
   and signs them with the app identity.
4. The in-app frontend argv gains
   `-in-process-plugin-server-path <Frameworks>/libSwiftInProcPluginServer.dylib -plugin-path <Frameworks>`.
   Our static `swift::performFrontend` dlopens Apple's server
   (`swift_inproc_plugins_handle_message`), and the server dlopens each plugin on
   first use. Nothing spawns.

**One Swift runtime:** `libMacroOSCompat` re-exports the OS `libswiftCore`, and
every Apple dylib binds `/usr/lib/swift/libswiftCore.dylib`. The sim probe
counts 1 `libswiftCore` image (`sim-dlopen-probe.txt`). Our static compiler's
swift-syntax is module `_CompilerSwiftSyntax`, while Apple's is
`CompilerSwiftSyntax`. Different mangled names, so they don't collide: in-app
logs show no ObjC "implemented in both" warnings.

## Step 1: inventory + macOS-only dependencies
Full per-dylib report: `deps-iphoneos.md` and `deps-iphonesimulator.md`
(`scripts/macro-deps.py`). It lists load commands and every bound import from
the chained fixups, checked against the SDK `.tbd` exports and the bundled
dylibs.

| Finding | Where | Fix |
|---|---|---|
| `Swift._stdlib_isOSVersionAtLeastOrVariantVersionAtLeast` (zippered-macOS availability entry point; iOS libswiftCore doesn't export it) | 10 dylibs: swift-syntax {Syntax, BasicFormat, SyntaxBuilder, CompilerPluginMessageHandling}, AppIntentSchemas, AppIntents, BaseBoard, FoundationModels, MMIO, Previews | `libMacroOSCompat.dylib`: re-exports libswiftCore + implements it (variant triple → `_stdlib_isOSVersionAtLeast`) |
| macOS bundle paths `X.framework/Versions/{A,C}/X` | Foundation, CoreFoundation, CryptoKit, private GRDBInternal | `install_name_tool -change` → `X.framework/X` |
| `/usr/lib/swift/libswiftIOKit.dylib` (no iOS overlay) | SwiftUI, SwiftData, AppIntents, FoundationModels, MMIO, AppIntentSchemas | none needed: `LC_LOAD_WEAK_DYLIB`, and only the weak `__swift_FORCE_LOAD_$_swiftIOKit` is imported |
| `@rpath/XcodeDefaultTools-6.4.2.1.9/../libX` install names | server + swift-syntax | rewritten to `@rpath/libX` |
| GRDBInternal (private framework, no SDK tbd) | AppIntentSchemas only | present in the iOS 27.2 sim runtime; **device presence unverified** |

Everything else resolves against the iOS SDK. That covers ObjC, libSystem,
libc++, Foundation's Swift symbols, swiftXPC/os/Dispatch/Darwin/ObjectiveC
overlays, and `_StringProcessing`.

Gotchas:
- `nm -m -u` misses most imports in these binaries (74 vs 1,365 binds in
  Previews). Use `dyld_info -fixups`.
- `cmd | grep -q` under `pipefail` reports a false "no match" (SIGPIPE).
  Capture the output first.

## Per-plugin load (simulator, iOS 27.2, `simctl spawn` + dlopen RTLD_NOW)
`sim-dlopen-probe.txt`. Sizes are the re-tagged iOS dylibs. "Used" means
`macros.swift` expands a macro from that plugin in-app.

| Dylib | Bytes | Loads | dlopen ms (first / warm deps) | Used |
|---|---:|---|---:|---|
| libSwiftInProcPluginServer (Apple) | 72,960 | ok, `swift_inproc_plugins_handle_message` found | 20.2 | yes |
| libSwiftUIMacros | 1,014,992 | ok | 2.4 | @State @Entry @Animatable |
| libPreviewsMacros | 915,456 | ok | 2.1 | #Preview @Previewable |
| libObservationMacros | 186,608 | ok | 1.4 | @Observable @ObservationIgnored/Tracked |
| libSwiftDataMacros | 308,848 | ok | 2.1 | @Model @Attribute @Relationship @Transient |
| libFoundationMacros | 292,160 | ok | 1.7 | #Predicate |
| libSwiftMacros | 581,808 | ok | 1.7 | @TaskLocal @DebugDescription |
| libAppIntentsMacros (+ AppIntentSchemas 3,543,488) | 765,648 | ok | 183.2 | — |
| libTipKitMacros | 437,232 | ok | 1.9 | — |
| libFoundationModelsMacros | 549,136 | ok | 2.9 | — |
| libStateReportingMacros | 84,672 | ok | 1.4 | — |
| libBaseBoardMacros | 517,888 | ok | 2.3 | — |
| libFinanceMacros | 88,512 | ok | 1.6 | — |
| libMMIOMacros | 370,768 | ok | 2.4 | — |

Shared deps: libSwiftSyntax 12,472,864; Parser 2,145,024; SyntaxBuilder
1,063,072; ParserDiagnostics 1,045,760; CompilerPluginMessageHandling 840,704;
SyntaxMacroExpansion 418,288; IfConfig 385,616; Operators 236,768; Diagnostics
226,688; BasicFormat 179,824; SyntaxMacros 162,672; LibraryPluginProvider
87,872; MacroOSCompat 49,968. Per-dylib dependency lists: `deps-iphoneos.md`.

The 183 ms for AppIntents is AppIntentSchemas pulling in CryptoKit, GRDBInternal
and sqlite. The ~160 ms first-dlopen in earlier probes was the first
Foundation-linking image.

## In-app results (simulator, `scripts/sim-run.sh`)
Each cell gives frontend time / stage peak footprint, then link time / peak.
`ledgerPeak` is the process lifetime peak. All runs exit 0, no diagnostics.
Raw data: `sim-runs/*.result.json`.

| Run | Frontend | Link | Ledger peak | Output |
|---|---|---|---|---|
| macros sim-target cold | 32.6 s / 741 MB | 199 ms / 45 MB | 743 MB | 235,776 B |
| macros sim-target warm | **551 ms / 91 MB** | 157 ms / 49 MB | 93 MB | 235,776 B |
| macros ios-target cold | 33.5 s / 740 MB | 231 ms / 45 MB | 743 MB | 250,032 B |
| macros ios-target warm | **574 ms / 92 MB** | 167 ms / 49 MB | 92 MB | 250,032 B |
| baseline app sim cold (same session) | 32.8 s / 742 MB | 210 ms / 43 MB | 745 MB | 84,592 B |
| baseline app sim warm (same session) | 167 ms / 70 MB | 157 ms / 49 MB | 71 MB | 84,592 B |
| Xcode swiftc on Mac, macros sim cold (reference) | 36.2 s / 871 MB fp | 168 ms (ld64) | — | — |

- **Macro cost:** warm +~385 ms and +~21 MB over the macro-free app sample.
  That covers plugin dlopen, the expansion round-trips and the larger program
  (SwiftData model types, 3× the code).
- **Cold:** module rebuild dominates. Plugins add nothing visible (32.6 vs
  32.8 s, 741 vs 742 MB).
- **Module cache:** 170–172 MB (SwiftData adds ~2 MB).

## Output verification vs Xcode (`sim-runs/`)
| Check | sim target | ios target |
|---|---|---|
| `otool -L` dylib set | same | same |
| LC_BUILD_VERSION | 7 (IOSSIMULATOR) 17.0 / 27.2 | 2 (IOS) 17.0 / 27.2 |
| `nm -u` | identical except: + `dyld_stub_binder` (lld, known benign, spike 1); − `SwiftUI.State.init(wrappedValue:)` | same |
| Runs | `notes/sim-macros-app.png`: Macros.app (in-app output, signed ad hoc) renders @Observable count, @Entry value, #Predicate count (2 starred from an in-memory SwiftData store), @TaskLocal value, @Animatable shape | not run (unsigned) |

**The `State.init(wrappedValue:)` difference:** root-caused with
`-dump-macro-expansions`. Xcode used its own frontend
(`expansions/xcode-27.2.txt`); ours used our iossim `swift-frontend` in the sim
with the re-tagged plugins (`expansions/ours-iossim.txt`, `scripts/expand-sim.sh`).

- All plugin expansions are textually identical. The only exception is JSON key
  order in `@Animatable`'s context string, which comes from dictionary hashing
  and is harmless.
- **Ours additionally expands the `@State` macro on the
  `__P_Previewable_Transform_Wrapper` struct that `#Preview { @Previewable
  @State var label … }` generates.** Xcode's swiftlang-6.4.2.1.9 frontend
  leaves that `@State` as the `State` property wrapper.
- So this is a compiler difference (OSS `swift-6.4.2-RELEASE` vs Apple's fork),
  not a plugin-loading difference. It only affects `#Preview` bodies, which
  are never executed in the app, and both lowerings are valid.

The first attempt to compare on the Mac used our host-built `swift-frontend`.
It failed with "not a valid macro implementation type": the host build's
*shared* `CompilerSwiftSyntax` dylibs collide with Apple's (ObjC "implemented
in both"). This doesn't apply in-app, where ours is static `_CompilerSwiftSyntax`.

## SDK slice
`macros.swift` adds 4 files per slice, namely the SwiftData and
`_SwiftData_SwiftUI` `.swiftmodule`/`.tbd`. They were traced from the Xcode
reference runs (`make-sdk-slice.py` over `work/dry/xcode-fullres/{ios,sim}-macros`)
and merged into `work/dist/slice/*`. Slice sizes: iphoneos 58 MB, iphonesimulator 57 MB.

## Sizes
| Item | Spike 1 | Spike 2a | Δ |
|---|---|---|---|
| `Frameworks/` (28 dylibs) | — | 28.4 MB (28,424 KB du) | +28 MB |
| Device `.app` | 179 MB | 208 MB | +29 MB |
| Device IPA (SideStore) | 54.6 MB (54,594,193 B) | **61.75 MB (61,751,097 B)** | +7.2 MB |
| Sim `.app` | 281 MB | 308 MB | +27 MB |

The 28 MB splits into 19.4 MB of swift-syntax, server and compat shim, 6.1 MB
of plugins and 3.5 MB of AppIntentSchemas. Shipping only the 6 plugins
`macros.swift` uses (3.3 MB) plus the swift-syntax closure would save ~6.3 MB.

## Device IPA
`work/dist/OnDeviceSwift-macros-sidestore.ipa`: 61,751,097 B, sha256
`bbdc0c885e1283da3473024f45ffa49e3abd6b4666375802b54dfc1d62804ac9`.

- **Build:** unsigned `xcodebuild archive` (`CODE_SIGNING_ALLOWED=NO`) →
  `scripts/package-ipa.sh`: Payload, 28 dylibs signed ad hoc first, then the
  app with `host/OnDeviceSwift.entitlements` (increased-memory-limit), verified
  with `codesign --verify --deep --strict`, then zipped.
- **Contents:** all 28 Frameworks dylibs are platform IOS. The picker shows
  `hello`, `app` and `macros` (`RunConfig.Sample.allCases`).
- **Still open on device:**
  - Does dyld + AMFI accept re-tagged Apple dylibs after SideStore re-signs
    them? (A kill criterion.)
  - Does GRDBInternal exist in the device cache? Only AppIntentsMacros needs it.
  - Memory on device.
