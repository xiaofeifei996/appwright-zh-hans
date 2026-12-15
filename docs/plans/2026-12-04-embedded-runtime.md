# Stage 6 plan: embedded LiveContainer runtime

Spec: `docs/specs/2026-12-04-embedded-runtime.md`. The spec wins wherever this plan disagrees with it. Branch: `stage6-phase0`. Phase 1 starts only after Evan's Phase 0 verdict is PASS.

Facts from reading LC at `f7965ef83fe2` (they change the design in small ways):
- **Signing is host-side.** `LCAppInfo.patchExecAndSignIfNeed` → `LCUtils.signAppBundleWithZSign` → `dlopen(@executable_path/Frameworks/ZSign.dylib)`. LiveProcess never reads the p12. It only checks that `certificatePassword != nil` (LCBootstrap.m:337); without one, iOS 26+ fails with "JITLess mode is required". So the "cert through the extension request" item sends **only the password**. The p12 stays in the host Keychain.
- **What breaks without an app group:** the cert accessors (`LCUtils.m:26`, `LCSharedUtils.m:121`). `containerLock.plist` silently becomes a no-op, which is fine with one guest. Bookmarks, private apps, data containers and scene hosting don't need a group.
- **Userinfo keys** (`AppSceneViewController.m:58-93`): `hostUrlScheme`, `selected` (the folder name), `selectedContainer`, `bookmarks`, `lcHomePath`.
- **Terminate** (`:241-248`): `_kill:SIGTERM`, then SIGKILL after 3 s. Exit is reported through the interruption/cancellation blocks → `appSceneVCAppDidExit`.
- **Patching needed:** `SecItemGuestHooksInit` (LCBootstrap.m:599) runs whenever `!isSideStore`, so it needs a patch. TweakLoader is already skipped by `dontInjectTweakLoader` + `dontLoadTweakLoader` (:683).

## Phase 0: device spike (gate)

### Vendored file list (`vendor/LiveContainer/`, same relative paths as upstream)
- `LiveContainer/`: `LCBootstrap.m`, `LCSharedUtils.{h,m}`, `LCMachOUtils.m`, `dyld_bypass_validation.m`, `Localization.m`, `utils.m`, all `*.h` in that directory, and the whole `Tweaks/` directory.
- `LiveContainer/LivePlugInSupport/`: **not vendored.** The spec lists it, but nothing on the single-guest path uses it, and `LivePlugIn.m` pulls in SideStore XPC. I'm dropping it under the spec's own rule that upstream stays unchanged apart from a small patch set. This is noted in PATCHES.md as the only deviation from spec §1.
- `LiveProcess/main.m`. Our own `Info.plist` and entitlements go in `host/LiveProcess/` instead of upstream's (see the end of the PATCHES.md section).
- `ZSign/`: whole directory. OpenSSL is not committed. `scripts/fetch-lc-deps.sh` downloads `krzyzanowskim/OpenSSL` release `3.6.5000` `OpenSSL.xcframework.zip`, checks a pinned sha256, and puts it in `vendor/LiveContainer/Dependencies/` (gitignored).
- `litehook/src/litehook.{c,h}` and `litehook/external/include/{dyld_cache_format,fixup-chains}.h`, taken as plain files from `LiveContainer/litehook@a7e9f599`, not as a submodule.
- `LiveContainerSwiftUI/Models/`: `LCAppInfo.{h,m}`, `LCContainer.swift`.
- `LiveContainerSwiftUI/Utilities/`: `LCUtils.{h,m}`.
- `LiveContainerSwiftUI/MultitaskSupport/`: `AppSceneViewController.{h,m}`, `UIKitHooks.m`, `UIKitPrivate+MultitaskSupport.h`.
- `vendor/LiveContainer/Shim/LCPath.swift`: our file. It contains only `struct LCPath`, extracted from upstream `Shared.swift:14`, which imports SwiftUI.
- `vendor/LiveContainer/UPSTREAM.md`: pin, litehook pin, OpenSSL URL and sha256, plus the re-vendor command.

### PATCHES.md entries
Each entry gives: file, why, and the diff hunk summary.
- **P-01** `LCMachOUtils.m`: drop the unused `#import "LCUtils.h"`.
- **P-02** `LiveProcess/main.m`: remove the `builtinSideStore` branch, the `XPCServer.h` import and the `LivePlugInMain` bootstrap branch.
- **P-03** `LiveProcess/main.m` `LiveProcessMain`: read `userInfo[@"certificatePassword"]` into an in-memory setter (`LCSharedUtils.setLaunchCertificatePassword:`). It is not written to `NSUserDefaults`, so it never reaches disk in the extension.
- **P-04** `LCSharedUtils.{h,m}` `certificatePassword`: return the in-memory value if set, otherwise call the host provider block (P-06). Remove the app-group suite read.
- **P-05** `AppSceneViewController.m`:
  - Add `certificatePassword` to the extension `userInfo`.
  - Replace the `LiveContainerSwiftUI-Swift.h` `MultitaskManager` with a static ObjC registry for one guest.
  - Drop the `DecoratedAppSceneViewController.h` and `PiPManager.h` imports.
- **P-06** `LCUtils.{h,m}`: trim to `certificateData`, `liveProcessBundleIdentifier`, `loadStoreFrameworksWithError2`, `signAppBundleWithZSign`, `signFilesWithZSignWithURLs`, `getCertTeamIdWithKeyData` and `validateCertificate…`. Drop the Swift header, Decorated, store/AltStore code, `launchMultitaskGuestApp` and `archiveIPA…`. Add `+[LCUtils setCertificateProvider:]` (a block returning p12 Data and password), so the host injects its Keychain store. This is dependency injection, not an app group.
- **P-07** `LCBootstrap.m:598`: gate `SecItemGuestHooksInit()` on `!guestAppInfo[@"lcDisableSecItemHooks"]`. Keychain isolation is out of scope, and we drop the shared keychain groups it relies on.
- **P-08** `LCAppInfo.m`: remove icon generation (the IconServices dependency) only if it won't link. Otherwise leave it.
- **Replaced, not patched:** `host/LiveProcess/Info.plist` and the entitlements.
  - Info.plist: `NSExtensionPointIdentifier=com.apple.ar.viewer`, principal class `LiveProcessHandler`, `FALSEPREDICATE`. No `liveprocess` URL scheme, so it can't collide with a stock LC install.
  - Entitlements: `get-task-allow` and `increased-memory-limit`. No app groups, keychain groups or HealthKit.

### Steps

**1. Vendor pristine files** (commit "vendor: LiveContainer f7965ef pristine")
- Files: `scripts/vendor-lc.sh <clone> [--check]`. It asserts HEAD == `f7965ef`, copies the list above, and `--check` prints the vendored files that differ from upstream. Also adds `UPSTREAM.md`, `scripts/fetch-lc-deps.sh` and a `.gitignore` entry for `Dependencies/`.
- TDD exception: vendoring.
- Verify: `scripts/vendor-lc.sh <clone> --check` shows no diffs; `scripts/fetch-lc-deps.sh` verifies the sha256.

**2. Licensing**
- Files: root `LICENSE` (AGPL-3.0 full text) and `NOTICE`.
  - NOTICE credits LiveContainer (AGPL-3.0), zsign (MIT), OpenSSL (Apache-2.0) and litehook (MIT, Lars Fröder).
  - Upstream license texts go in `vendor/LiveContainer/LICENSES/`: LC `LICENSE` and `litehook/LICENSE`.
- zsign and OpenSSL ship no license file in the LC tree. Take them from upstream zsign (zhlynn/zsign) and the OpenSSL 3.x `LICENSE.txt` inside the xcframework zip, and confirm the ZSign file headers match.
- TDD exception: legal text.
- Verify: `ls LICENSE NOTICE vendor/LiveContainer/LICENSES/*`.

**3. Apply patches** (commit "vendor: LiveContainer patch set P-01..P-08")
- Files: the ones listed in PATCHES.md, plus `vendor/LiveContainer/PATCHES.md`.
- TDD exception: vendored glue.
- Verify: `scripts/vendor-lc.sh <clone> --check` lists exactly the files that PATCHES.md names.

**4. XcodeGen targets** (`host/project.yml`)
- `LiveContainerShared`: framework.
  - `FISHHOOK_EXPORT=1`, `OTHER_CFLAGS=-fcommon`, `DEFINES_MODULE=YES`, gnu++20.
  - Header search paths for `LiveContainer`, `Tweaks`, `litehook/src` and `litehook/external/include`. These are needed because LC relied on Xcode header maps.
- `ZSign`: `library.dynamic`, linked against `Dependencies/OpenSSL.xcframework`, embedded as `Frameworks/ZSign.dylib`.
- `LiveProcess`: `app-extension`, bundle ID `studio.blackpaw.ondeviceswift.LiveProcess`, `DEAD_CODE_STRIPPING=NO`, `ENABLE_DEBUG_DYLIB=NO`. Embedded at `PlugIns/LiveProcess.appex` (the path `LCUtils.m:42` expects).
- Host target changes:
  - Add the `LCAppInfo`, `LCUtils`, `AppSceneViewController`, `UIKitHooks`, `LCContainer.swift` and `LCPath.swift` sources.
  - Add bridging header `host/Sources/Runtime/LCRuntime-Bridging.h`.
  - Add `CFBundleURLTypes` `ondeviceswift` and add `sidestore` to `LSApplicationQueriesSchemes`. The `livecontainer` entry stays until Phase 1.
- `build-device-ipa.sh` calls `fetch-lc-deps.sh` first.
- If the vendored ObjC won't build for iphonesimulator, exclude the runtime sources for `sdk=iphonesimulator*`. Step 8's bridge then gets a sim stub.
- TDD exception: build config.
- Verify, as a background job: `heavy scripts/build-device-ipa.sh s6p0-build`.
  - `unzip -l work/dist/OnDeviceSwift-s6p0-build-sidestore.ipa | grep -E 'PlugIns/LiveProcess.appex/|Frameworks/(ZSign.dylib|LiveContainerShared.framework/)'`
  - `plutil -p` on the extracted appex `Info.plist`.
  - The `heavy scripts/sim-e2e.sh` build still passes.

**5. Cert callback parser** (EditRunKit `Runtime/CertificateCallback.swift`)
- Interface: `CertificateCallback.importURL(callbackScheme:) -> URL` builds `sidestore://certificate?callback_template=<pct-encoded ondeviceswift://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)>`. `parse(_ url: URL) -> Result<ImportedCertificate, CertificateCallbackError>`.
- Failing tests first:
  - Round-trip of the template.
  - Wrong scheme or host is rejected.
  - Missing `cert` or `password` is rejected.
  - Invalid base64 is rejected (strict, as upstream).
  - Empty data is rejected.
  - A percent-encoded `+` and `/` in the base64 survive.
  - The error description never contains the password or cert bytes.
- Verify: `swift test --package-path host/EditRunKit --filter CertificateCallback`.

**6. Guest installer layout** (EditRunKit `Runtime/GuestInstaller.swift`)
- Interface: `GuestInstaller(root: URL, fileManager:)` and `install(app: URL, bundleId: String) throws -> InstalledGuest(appURL, dataUUID)`.
- It writes `Documents/Applications/<bundleId>.app`, with `LCAppInfo.plist` inside the bundle. The plist has `LCDataUUID`, `dontInjectTweakLoader=YES`, `dontLoadTweakLoader=YES` and `lcDisableSecItemHooks=YES`, and `containers` follows LCAppInfo.m:138. It also creates `Data/Application/<uuid>`.
- Failing tests first:
  - Fresh install layout and plist keys.
  - Reinstall keeps the same `dataUUID` and leaves the data directory untouched.
  - Reinstall replaces the old binary.
  - A `bundleId` containing `/` or `..` is rejected.
  - A missing source `.app` throws.
- Verify: `swift test --package-path host/EditRunKit --filter GuestInstaller`.

**7. Spike record** (EditRunKit `Runtime/RuntimeSpikeRecord.swift`)
- A Codable record:
  - Device and iOS version.
  - Host and extension bundle IDs (the App IDs used).
  - Cert present (bool) and cert team ID.
  - Per cycle: build, install, sign and verify durations, `checkCodeSignature` result, launch→first-scene time, edit→run total, exit reason (SIGKILL, crash, user stop), and errors verbatim.
- Failing test: a record built with a known p12 and password, once encoded, contains neither the password nor any base64 slice of the p12. That is the cert-exclusion invariant.
- Verify: `swift test --package-path host/EditRunKit --filter RuntimeSpikeRecord`.

**8. Host runtime glue** (`host/Sources/Runtime/`)
- `KeychainCertificateStore`: `kSecClassGenericPassword`, `WhenUnlockedThisDeviceOnly`. It is registered via `LCUtils.setCertificateProvider` at app start.
- `onOpenURL` in `App.swift` → `CertificateCallback.parse` → store.
- `LCRuntimeBridge`, behind a `GuestRuntime` protocol so it can be stubbed:
  - `sign(InstalledGuest)` runs `patchExecAndSignIfNeed` with force on the first cycle, then `checkCodeSignature`.
  - `launch(InstalledGuest) -> UIViewController`: an `AppSceneViewController` with `selected` and `selectedContainer`.
  - `stop()` (SIGTERM path), `kill()` (immediate `_kill:SIGKILL`) and `onExit`.
- No logging of p12 or password anywhere.
- TDD exception: device-only private-API glue.
- Verify: device build compiles (step 11).

**9. Spike guest sample**
- `samples/spike.swift` is the Stage 3 `samples/app.swift` Hello plus three additions:
  - a `TextField`, for the keyboard criterion
  - a "Build N" label substituted at build time, so each rebuild is visibly new
  - an `@AppStorage` tap count, to observe that the data container persists
- It's built in-app through the existing `Runner` + `GuestPackager` path (`Runner.swift:225`) in fixed bundle-ID mode, so the bundle ID stays stable.
- TDD exception: sample fixture.
- Verify: `scripts/sim-run.sh sim spike` compiles and renders in the simulator.

**10. Spike screen** (`host/Sources/Runtime/RuntimeSpikeView.swift`)
- Reached from a toolbar "Runtime spike" button. Phase 1 removes it.
- Rows:
  - Cert status and team ID, plus "Import from SideStore".
  - "Build + install + launch Hello". It presents the guest in a full-screen modal with a floating control: Back (the guest keeps running), Stop, **Kill (SIGKILL)** and Rebuild.
  - "Show app" while a guest is running.
  - "Rebuild ×1": terminate, then build N+1, install, sign and launch.
  - A live cycle log.
- Each cycle appends to `Documents/runs/<ts>-runtime-spike/spike.json` and `log.txt`.
- Add `spike.json` to the `RunsExporter.swift:9` name list, so "Share all runs" includes it.
- TDD exception: UI.
- Verify: launches in the simulator with the stub runtime, and "Share all runs" zip contains `spike.json`.

**11. Review gate, then build**
- Fresh-context `review` of `git diff main...stage6-phase0`. Bar: P0/P1, cert leakage, anything that would fail the device checklist. Then `heavy scripts/build-device-ipa.sh s6p0`.
- The orchestrator gets the IPA to Evan.

**12. Evan's device checklist (iOS 27.2.1, SideStore)**

| # | Check | Pass | Kill |
|---|---|---|---|
| 1 | SideStore installs `OnDeviceSwift-s6p0` | Installs; note every App ID SideStore registers | — |
| 2 | Open Runtime spike → Import from SideStore | Team ID shown | — |
| 3 | Build + install + launch | Hello "Build 1" renders | "extension not found" or no scene: **kill** |
| 4 | Tap the button; type in the field | Count increments; keyboard input appears | No input: **kill** (scene hosting) |
| 5 | Signature row | `checkCodeSignature` OK | Rejected after sign: **kill** |
| 6 | Kill (SIGKILL) | Editor still running; record shows exit | Editor dies: fail |
| 7 | Rebuild ×1, three times | Builds 2, 3, 4 render; tap count persists (not gating) | Any cycle fails: fail |
| 8 | Back, then Show app | Same guest, same state | — |
| 9 | Share all runs | Zip contains `spike.json` | — |

On any kill: stop, share runs, and keep stock LC.

**13. docs/history/RESULTS.md "Stage 6 / Phase 0"**
- Verdict, App IDs used, edit→run times against Stage 3's 11–18 s, crash isolation, and any deviations.
- Docs only.

## Phase 1: integration (step level; gets detailed after PASS)
1. Promote `GuestRuntime` (device) and add `StubGuestRuntime` (simulator, scripts). Delete the spike screen and `samples/spike.swift`.
2. Run records:
   - Replace `BuildHandoffLedger` and `HandoffEligibility` fields with launch fields: install, sign, launch time and guest outcome.
   - Write the cert-out-of-records test (TDD).
3. Build & Run:
   - Packager → installer → sign → launch.
   - One guest at a time: terminate before relaunch.
   - Missing or rejected cert → explanation + Import.
4. The agent's success handoff takes the same path.
5. Guest UI:
   - Full-screen host with floating Back, Stop and Rebuild.
   - Toolbar "Show app".
   - "App stopped (crashed)" banner with exit info.
6. Settings: "Import certificate from SideStore" and an Acknowledgements screen (LICENSE and NOTICE).
7. Removals:
   - `Handoff.swift`, `IPAServer.swift`, `AutoLaunchController.swift` and `EditRunKit/AutoLaunch.swift`.
   - The `livecontainer` query.
   - The LC prerequisites in docs and device steps.
8. Simulator: `sim-e2e.sh`, `sim-agent-e2e.sh` and `sim-agent-chat-e2e.sh` all green with the stubbed launch.
9. Review gate → device IPA → Evan runs the Phase 1 checklist from the spec → docs/history/RESULTS.md "Stage 6".

## Risks
- **SideStore and the extension.** SideStore may not re-sign or register a `com.apple.ar.viewer` appex for a non-LC app. This is the main kill risk, and checklist step 1/3 exposes it.
- **App ID quota.** The extension uses one more App ID. A free account allows 10 per 7 days, so a few test reinstalls with bundle-ID churn can exhaust it. Keep IDs stable.
- **Cert rotation.** The imported cert changes when SideStore refreshes or re-provisions. `checkCodeSignature` checks kernel acceptance, not expiry, so a stale cert shows up as a launch failure. Phase 1 needs the rejected-cert path.
- **UIKitHooks in the host process.** It swizzles UIKit in our editor process and could disturb the Runestone or SwiftUI editor. Watch for UI regressions on the device.
- **Simulator builds.** The vendored private-API code may not compile for iphonesimulator. Mitigation is the SDK-conditional exclusion plus a stub (step 4).
- **No container lock.** `containerLock` is a no-op without an app group. Safe only while there is one guest.
- **Private API drift.** `_UISceneHostingController` and `NSExtension` private API can change on iOS updates. The pin is known good on 27.2.1 only.
- **OpenSSL download.** It's a binary fetched from GitHub releases. The sha256 pin is mandatory.

## Open questions for Evan
1. **License variant and copyright holder** for root `LICENSE`/`NOTICE`: AGPL-3.0-only or -or-later? Holder "Blackpaw Studio" or "Evan Coleman"? (LC's own variant decides what's compatible. I'll confirm it in step 2.)
2. **Apple ID type** behind SideStore: free or paid? A free account makes the App ID quota (Risks) a real gate for repeated spike installs.
## Orchestrator resolutions (2026-12-04)
1. Dropping LivePlugInSupport is accepted. Nothing on the single-guest path uses it.
2. Passing only the cert password to LiveProcess is accepted. The p12 stays in the host Keychain,
   which meets the spec's "no app group" requirement.
3. License: our code is AGPL-3.0-or-later and the copyright holder is Blackpaw Studio. NOTICE keeps
   LC's own terms (AGPL-3.0). In step 2, confirm LC's exact variant. If LC is -only, use
   AGPL-3.0-only for the combined work.
4. The App ID question is not blocking. Keep the bundle IDs stable. Evan reports the App IDs used
   in checklist row 1.
5. Branch: work on `stage6-phase0`, branched from main.

## Deviations (Phase 0 implementation, 2026-12-04)
1. **LivePlugInSupport is vendored** (unchanged), per spec §1. Dropping it fails to link: `LCBootstrap.m`
   calls `NSExtensionGuestHooksInit` and `GuestExtensionHooksInit` from it. Both calls are gated off on our
   path (`helperProcessesSupport` unset; `LCRunGuestExtension` unused). Resolution 1 is moot.
2. **LiveProcess keeps the `liveprocess` URL scheme.** `LiveContainerMain` sets `isLiveProcess` by reading
   that scheme from the appex Info.plist. Extension URL types aren't registered with LaunchServices, so it
   can't collide with stock LC. Recorded in PATCHES.md.
3. **P-08 is a shim, not a patch.** `Shim/LCAppInfoStubs.m` supplies inert icon/classic-mode functions, so
   `LCAppInfo.m` stays pristine. `Shim/LCPath.swift` also defines an empty `BuiltInSideStoreAppInfo` so the
   unchanged `LCContainer.swift` compiles.
4. **P-06 keeps `isTXMScriptRequired` and `base64EncodedUniversalJITScript`** (LCAppInfo.m calls them) and
   drops `liveProcessBundleIdentifier`'s fallback to a stock LC install's extension.
5. **No `FISHHOOK_EXPORT`.** Upstream f7965ef has no such define and vendors no fishhook.
6. **Appex Info.plist/entitlements live in `project.yml`** (`info.properties`/`entitlements.properties`):
   XcodeGen regenerates both files from there. The appex sets `CURRENT_PROJECT_VERSION`/`MARKETING_VERSION`;
   without them it has no `CFBundleVersion` and installd rejects it ("bundleVersion must be set").
7. **`build-device-ipa.sh` is not wrapped in an outer `heavy`.** It already runs its `xcodebuild` under
   `heavy`; an outer `heavy` holds a slot while the inner one waits for the other, which deadlocks (and
   trips the idle watchdog) whenever another job holds a slot.
8. **OpenSSL license** comes from openssl/openssl tag `openssl-3.6.0` (`LICENSE.txt`); the release zip ships
   none. The sha stamp lives beside the xcframework, not inside it (the bundle is code-signed).
9. **`GuestInstaller` also creates `Documents/Tweaks`.** `AppSceneViewController` bookmarks it on every
   launch, and a nil bookmark crashes the host.
10. **The Runtime Spike entry lives in the project list's More menu**, next to Lab. `EditorRootView` holds the
   `RuntimeSpikeModel`, so a running guest survives closing the screen, and presents it full screen.
11. **`-runtime-spike` / `-share-runs` launch arguments.** `idb ui tap` fails with Xcode 27.2 (SimulatorKit
   missing), so these two arguments drive step 10's simulator check: open the spike and run one cycle, and open
   Share all runs. Both go when Phase 1 removes the spike.
12. **`RuntimeSpikeRecord.redact` is public**, so `log.txt` gets the same certificate scrub as `spike.json`.
13. **Follow-up (not fixed): `sim-run.sh`/`sim-guest.sh` pick the "newest" run by name sort**, so `gate0-*` and
   `g0run-*` directories sort after the timestamped ones and get picked instead. This bug predates Stage 6.
14. **Accepted risk (review P2): `GuestInstaller` follows symlinked ancestors of its root.** The root is our own
   sandbox's Documents directory, and only our process creates anything under it.
6. Accepted risk (review of 41f0df8): p12 validation runs on the main actor. A crafted p12 with a huge
   KDF iteration count could stall the app until the watchdog kills it. Downgraded to P2: it needs
   another app to fire our callback inside the user's 5-minute, single-use import window. The worst
   outcome is a relaunch with nothing lost (the identity is untouched and projects are autosaved).
   Phase 1 moves validation off the main thread.

## Phase 1 detailed plan (2026-12-04, after Phase 0 PASS): integration plan (detailed)

Starts from `stage6-phase0` after the Phase 0 device PASS. The spec wins any conflict. All verification commands run from the repo root. Swift unit tests use `swift test --package-path host/EditRunKit --filter <Name>` (shown as **ERK** `<Name>`). Simulator scripts run in the background as `heavy scripts/<x>.sh`. `build-device-ipa.sh` is never wrapped in `heavy` (Deviation 7).

## Decisions taken here
- **Remove the spike screen and spike sample. Don't keep them as a debug tool.** Phase 1's Build & Run runs the same install → sign → launch pipeline on real projects. The new launch record carries the same timings, and Settings shows the cert status. The one thing only the spike had was the SIGKILL button. Checklist step 5 now covers that with a guest that calls `kill(getpid(), SIGKILL)`, and on the simulator `StubGuestRuntime.simulateCrash()` covers it. Keeping the spike would mean maintaining a second launch path that bypasses `GuestLauncher`. `-runtime-spike` and `-share-runs` go too (Deviation 11). The cert-redaction invariant moves to the launch record.
- **Keep the handoff gating logic, renamed.** `BuildHandoffLedger` becomes `BuildLaunchLedger` and `HandoffEligibility` becomes `LaunchEligibility`. Agent builds still must not launch until the request finishes, and then exactly that request's build launches. Only the names and the action change.
- **Exit info is limited.** The extension reports no exit status (`GuestEvent.exited`). So "exit info" means the time the guest ran, whether we requested the exit, and the last `.failed` message. Crashed = exited without a stop, replace or back request.
- **Present the guest from the topmost presenter.** A `.guestPresentation(launcher)` modifier goes on `EditorRootView` and on `AgentChatSheet`. The launcher keeps a stack of hosts and only the top one presents. Without this, an agent-success launch while the chat sheet is open would fail to present from the root.

## Chunk A: runtime core (EditRunKit logic and launcher). Review point A.
**A1. `GuestSession` reducer** (EditRunKit `Runtime/GuestSession.swift`, pure, in the same style as `AutoLaunch`)
- States: `idle`, `preparing(build)`, `running(build, shown)`, `exited(build, ExitReason)`.
- Events: `launchRequested`, `started`, `firstScene`, `failed(msg)`, `exited`, `stopRequested`, `backRequested`, `showRequested`.
- Effects: `terminateCurrent`, `present`, `dismiss`, `record(outcome)`.
- Failing tests first:
  - a launch while running emits `terminateCurrent` before the new launch (one guest)
  - an unrequested exit becomes `.crashed`, a Stop becomes `.stopped`, a replace becomes `.replaced`
  - Back keeps the state `running` with `shown=false`; Show sets `shown=true`
  - `failed` before `firstScene` becomes `.launchFailed` with the message
  - an exit while hidden is still recorded
- Verify: **ERK** `GuestSession`.

**A2. `LaunchPreflight` and `GuestLaunchRecord`** (EditRunKit `Runtime/`)
- `LaunchPreflight.check(requiresCertificate:hasCertificate:extensionBundleId:) -> .ok | .certificateMissing | .extensionMissing`.
- `GuestLaunchRecord` (Codable) fields:
  - `runtime` ("embedded" or "stub")
  - `installMs`, `signMs`, `verifyMs`, `signatureValid`
  - `launchToFirstSceneMs`, `editToRunMs`
  - `outcome` (`launched`, `stopped`, `crashed`, `replaced`, `launchFailed`, `signFailed`, `signatureRejected`, `certificateMissing`, `extensionMissing`)
  - `detail`, `ranForMs`
- Move `RuntimeSpikeRecord.redact` into `CertificateRedactor`. Every `detail` string goes through it.
- Failing tests first:
  - each preflight case
  - **cert exclusion:** a record built from errors containing a known p12 and password, once encoded, contains neither the password nor any base64 slice of the p12
  - the record round-trips
- Verify: **ERK** `LaunchPreflight|GuestLaunchRecord|CertificateRedactor`.

**A3. p12 validation off the main actor** (closes accepted risk 6)
- Split `CertificateImportGate.handle` into two calls:
  - `mutating claim(_ url) -> .ignored | .rejected | .validate(ImportedCertificate)`. This consumes the pending import.
  - `complete(_ cert, _ validation) -> CertificateImportOutcome`. This saves the cert.
- Add EditRunKit `CertificateImportCoordinator` (`@MainActor`), which takes `validate: @Sendable (ImportedCertificate) async -> Result<String, CertificateImportRejection>`.
- In `RuntimeServices`, pass a closure that runs `Task.detached { validator.validate($0) }`. Make `teamId(for:)` `nonisolated` on `GuestRuntime`, `LCRuntimeBridge` and the stub. Add `isImporting` for the UI.
- Failing tests first:
  - while a validator is suspended, a second callback is handled on the main actor and returns `.ignored(.notPending)`, which proves the main actor isn't blocked
  - the validator never runs on the main thread (`!Thread.isMainThread` is recorded)
  - all existing gate tests are ported to `claim` and `complete`
- Verify: **ERK** `CertificateImport`.

**A4. `GuestLauncher`** (`host/Sources/Runtime/GuestLauncher.swift`, `@MainActor @Observable`, owned by `RuntimeServices`)
- `launch(guest: GuestPackage, projectID:, runDirectory:, editStartedAt:) async -> GuestLaunchRecord` runs preflight → `GuestInstaller` → `runtime.sign(force: first install of this bundle)` → `runtime.launch`. It drives `GuestSession` and writes `launch` into `result.json` plus `launch:` lines in `log.txt`, using the record's redaction.
- It also exposes:
  - `stop()`, `back()`, `show()`
  - `rebuild` (closure set by the presenter)
  - `runningProjectID`, `lastExit`, `isShowingGuest`
  - the hidden-exit poll (ported from `RuntimeSpikeModel`) and the host stack
- Add `requiresCertificate` to `GuestRuntime`: false on the stub, so the simulator never needs a cert. Add `StubGuestRuntime.simulateCrash()`.
- TDD exception: MainActor glue over A1/A2, whose logic is tested there.
- Verify: `heavy scripts/sim-e2e.sh` still builds and passes (nothing is wired yet).

**Review A:** dispatch `review.security` on the A range. Bar: P0/P1 and any cert leak or main-actor block.

## Chunk B: wire Build & Run, the agent and chat; e2e assertions. Review point B.
**B1. Rename the gating types.** `git mv` to `BuildLaunchLedger` and `LaunchEligibility`, with their tests. Semantics are unchanged, so the existing tests are the guard.
- Verify: **ERK** `BuildLaunchLedger|LaunchEligibility`.

**B2. `ProjectBuildModel`**
- Remove `HandoffStatus`, `handoff`, `autoLaunch`, `runLog: HandoffLog`, the `system: HandoffSystem` init parameter, `scenePhaseChanged` and `launchLastBuild`.
- Rename `handsOffToLiveContainer` to `launchesAfterBuild`, and `handOff(build:)` / `handOffLastBuild()` to `launch(build:)` / `launchLastBuild()`.
- Inject `GuestLauncher` (from `EditorEnvironment`). Add `launchStatus` (preparing, running, exited(reason), blocked(preflight/sign error)).
- `StubProjectBuilder.swift:46-50` stops faking a URL.
- `AgentRunner.Outcome.succeeded(handoff:)` becomes `succeeded(launched:)`. Update `AgentRunPresentation`/`AgentChatPresentation` and `AgentBuildAdapter.swift:25-41` (`handOff: false` → `launch: false`).
- Failing tests first: update `AgentRunnerTests` (:99, :127, :153, :314), `AgentRunPresentationTests:46` and `AgentChatPresentationTests` to `launched`, so they fail until renamed.
- Verify: **ERK** `AgentRunner|AgentRunPresentation|AgentChatPresentation`.

**B3. E2E verdicts**
- `E2EVerdict.hasHandoffURL` → `launched`, true only when `result.json` has `launch.outcome` = `launched`.
- `AgentE2EVerdict`/`AgentChatE2EVerdict` `handoffURLCount` → `launchCount`: the count of `GuestLaunchRecord`s with outcome `launched`, taken from `GuestLauncher`'s injectable event sink, not from log text.
- `E2EVerdict` adds a crash step: after the last good build, the harness calls `simulateCrash()`. Pass requires outcome `crashed`, `lastExit` set, and the editor alive (the next scripted build runs).
- Failing tests first: update `E2EVerdictTests` and the two agent verdict tests to the new fields and cases:
  - a failed build launches nothing
  - an agent build that launches before the end fails
  - launch counts must equal one per successful chat request
  - a crash that isn't recorded fails
- Then update `E2E.swift`, `AgentE2E.swift` and `AgentChatE2E.swift` to write `launchRecorded`/`launchCount`/`crashRecorded`.
- Verify: **ERK** `E2EVerdict`.

**B4. Scripts**
- `sim-e2e.sh:59` prints `launchRecorded` and `crashRecorded`. Pass is still the app's `pass`.
- `sim-agent-e2e.sh:42` and `sim-agent-chat-e2e.sh:4,37` print `launchCount` and fix the header comment.
- `sim-agent-live.sh:10-12` and `agent-live-verdict.py:7,44-56,98-99` require `launchCount>=1` and `launch.runtime=="stub"`.
- `sim-guest.sh`: drop the `-handoff` mode and the IPA server (L2-3, L26, L40). Keep the direct guest launch (:82).
- TDD exception: glue scripts.
- Verify, all in the background:
  - `heavy scripts/sim-e2e.sh`
  - `heavy scripts/sim-agent-e2e.sh`
  - `heavy scripts/sim-agent-chat-e2e.sh`
  - `sim-agent-live.sh` with Haiku, once, only after asking Evan (live API spend)

**Review B:** dispatch `review` on the B range. Bar: P0/P1, plus any path where an agent build launches early or twice.

## Chunk C: UI (§5) and Settings. Review point C.
**C1. Guest presentation**
- `host/Sources/UI/GuestPresentation.swift`: the `.guestPresentation` modifier (fullScreenCover of a `UIViewControllerRepresentable` around the runtime controller) and a floating capsule with **Back to editor**, **Stop** and **Rebuild**.
- Rebuild calls `builder.build(projectID: runningProjectID)`. The launcher terminates the old guest first (A1).
- Apply the modifier in `EditorRootView` and `AgentChatSheet`.
- TDD exception: UI.
- Verify: the simulator e2e capture `shot-final` shows the stub guest with its controls (add a `shot-guest` capture to `E2E.swift`).

**C2. Editor surfaces**
- `ProjectView` toolbar: **Show app** when `launcher.runningProjectID == project.id`.
- `PipelineNoticeView` (:35-47):
  - "App stopped (crashed)" plus how long it ran and the last error
  - certificate missing or rejected: the reason plus an **Import from SideStore** button (`RuntimeServices.beginImport`)
  - extension missing: "reinstall via SideStore"
- `AgentSharedViews.HandoffLine`, `AgentChatHistory:167-183` and `BuildContract:61-62,103-109` get launch wording. `EditorRootView:48` drops the handoff status.
- TDD exception: UI copy. Verify with the sim e2e `shot-*` captures (crash banner after `simulateCrash`).

**C3. Settings**
- `host/Sources/UI/SettingsView.swift`, opened from the `ProjectListView` More menu, replacing the "Runtime spike" item:
  - Signing certificate: team ID or "Not imported", Import from SideStore, `importMessage`, a spinner while `isImporting`
  - Runtime: whether the extension is found
  - Acknowledgements
- `AcknowledgementsView` shows the bundled `LICENSE`, `NOTICE` and `vendor/LiveContainer/LICENSES/*`, added as resources in `project.yml`.
- TDD exception: UI.
- Verify: `unzip -l` of the device IPA lists `LICENSE` and `NOTICE`. A sim screenshot of Settings via a `-ui-demo settings` scene (`UIDemo.swift:53`).

**Review C:** dispatch `review` on the C range. Bar: P0/P1 and any modal-stacking bug a user can hit.

## Chunk D: removals (§6), spike removal and docs. Review point D.
**D1. Delete dead code**
- `Handoff.swift`, `IPAServer.swift`, `AutoLaunchController.swift`, `EditRunKit/AutoLaunch.swift` and `AutoLaunchTests.swift`.
- The Lab's handoff buttons and the `-handoff`/`-stay` args (`App.swift:112-118, 216-250`).
- IPA zipping in `GuestPackager:49`. The `.app` is the install source; rename `liveContainerBundleName` to `installFolderName`.
- `livecontainer` from `LSApplicationQueriesSchemes` (`project.yml:73`, `Info.plist:34-37`). `sidestore` and `ondeviceswift` stay.
- Spike: `RuntimeSpikeView`, `RuntimeSpikeModel`, `RuntimeSpikeRecord` and its test, `samples/spike.swift`, `RunConfig.Sample.spike`, `Runner.sourcePath`, `spike.json` in `RunsExporter:10`, and the `-runtime-spike`/`-share-runs` args.
- TDD exception: deletion.
- Verify:
  - `rg -n -i 'livecontainer://|IPAServer|HandoffController|AutoLaunch|RuntimeSpike|handsOffTo' host scripts` is empty, except for vendor and the `liveprocess` scheme
  - full **ERK** suite
  - `heavy scripts/sim-e2e.sh`

**D2. Docs**
- New `notes/device-steps.md`: SideStore install of OnDeviceSwift, Settings → Import certificate, Build & Run, App IDs (host and LiveProcess).
- `notes/livecontainer-handoff.md` and `notes/livecontainer-research.md` get a "Superseded by Stage 6" banner.
- `docs/history/RESULTS.md`: historical stage sections stay as they are; add a Stage 6 pointer.
- Old specs and plans stay as historical records.
- Update the memory note "LC needs nightly…" after the device PASS.
- TDD exception: docs. Verify: `rg -n 'multitask|livecontainer' notes/device-steps.md` is empty.

**Review D:** `review` on the D range (mechanical; one round).

## Chunk E: integration gate
1. Check the load average; then run the full **ERK** suite and all three sim e2e scripts. Ask Evan before the single `sim-agent-live.sh` run.
2. Fresh-context `review` of `git diff stage6-phase0-pass...HEAD` (tag the Phase 0 tip first). Bar: P0/P1, cert leaks, and anything that would fail the device checklist.
3. Run `scripts/build-device-ipa.sh s6p1`, then `unzip -l` to check for `PlugIns/LiveProcess.appex`, `ZSign.dylib`, `LICENSE` and `NOTICE`. The orchestrator gets the IPA to Evan.

## Device checklist (Evan, iOS 27.2.1, SideStore), from spec Phase 1

| # | Check | Pass |
|---|---|---|
| 1 | Uninstall standalone LC, or ignore it; SideStore installs `OnDeviceSwift-s6p1` | Installs; App IDs unchanged from Phase 0 |
| 2 | Settings → Import certificate from SideStore | Team ID shown; UI never freezes during import |
| 3 | Build & Run ×3 on one project (edit between runs) | Each build renders full screen; Back → Show app keeps state; Rebuild from the capsule works; data persists |
| 4 | Ask the agent for one follow-up | It finishes, then the request's build launches over the chat; no launch mid-request |
| 5 | Crash a guest deliberately (`kill(getpid(), SIGKILL)` behind a button) | Editor alive; "App stopped (crashed)" shown |
| 6 | Share all runs | `result.json` has `launch` records (install, sign, launch, outcome) and no cert or password |

Then add a docs/history/RESULTS.md "Stage 6" section: Phase 0 verdict, edit→run time against Stage 3's 11–18 s, App IDs, crash isolation, device verdict.

## Risks
- **Modal stacking:** presenting over the agent chat sheet, plus SwiftUI dismissal races with a guest exit. The host stack in C1 is the mitigation; device step 4 tests it.
- **OpenSSL off the main thread:** `getCertTeamId` must be thread-safe off main. It's a single call with no shared state, but watch for it on device step 2.
- **Rebuild termination races:** SIGTERM then 3 s SIGKILL while a new launch starts. `GuestSession` serialises this, but the old exit callback can fire late, so tag events with the build number.
- **The stub hides scene-hosting regressions:** the simulator only proves wiring. UIKitHooks running in the editor process are still device-only (watch the Runestone editor on step 3).
- **Cert rotation:** after a SideStore refresh, `signatureRejected` must route to the Import prompt (C2). That isn't exercised unless Evan rotates; note it as untested if so.
- **Dropping the IPA zip** changes the `GuestPackager` outputs that `sim-guest.sh` and the Lab may read; D1's grep and the sim run catch it.
- **App ID quota:** keep the bundle IDs fixed; no new extension or target IDs in Phase 1.
### Orchestrator resolutions, Phase 1
1. Settings: if a settings screen already exists (AgentSettingsView: API key and model), add the
   Signing certificate, Runtime and Acknowledgements sections to it, or link them from it. Don't
   add a second, competing Settings entry point.
2. Phase 0 recorded all four exits as `sigkill`. A1's `.replaced` and `.stopped` outcomes must
   come from the request that caused the exit, not from the signal, and a test must cover it.
3. Tag the Phase 0 tip as `stage6-phase0-pass` before Chunk A.
