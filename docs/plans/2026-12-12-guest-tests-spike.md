# Guest tests — Phase 0 spike plan

The spec is `docs/specs/2026-12-12-guest-tests.md`, and the spec wins any conflict. Work happens on branch `spike/guest-tests`. The report goes in `docs/history/SPIKE-guest-tests.md`. Answer the questions in order and stop at the first hard NO.

## Known facts (verified 2026-12-12 with Xcode 27.2 27B52 and Swift 6.4.2)

- **Testing frameworks.** `iPhoneOS.platform/Developer/Library/Frameworks/` contains:
  - `Testing.framework`: fat arm64+arm64e, 7.2 MB, with a `Modules/` folder that holds `arm64-apple-ios.swiftinterface` and the cross-import overlays.
  - `_Testing_Foundation.framework`.
  - Testing depends on `@rpath/lib_TestingInterop.dylib`, which is in `Developer/usr/lib`.
  - XCTest, XCTestCore and libXCTestSwiftSupport sit alongside. The simulator platform has the same set.
- **Entry points.** `_swt_abiv0_getEntryPoint`, `__swiftPMEntryPoint(passing:) async -> CInt` and `ABI.v0.entryPoint` are all present.
- **Macro plugin.** `host/plugins/testing/libTestingMacros.dylib` is 751 KB and needs the SwiftSyntax* libraries, which are already bundled. `scripts/retag-plugins.sh:21,37` only collects the top-level `plugins/*.dylib`, so this subfolder is skipped today.
- **SDK fetch.** There is no `SDKFetcher`. The SDK comes through `RangeFetcher` plus `scripts/sdk-index/iphoneos-27.2.json`, which `build_sdk_index.py` builds. Index paths are relative to the `iPhoneOS.sdk` prefix. The current download is 308,694,968 B.
- **Build.**
  - `BuildPipeline.run` (`host/Sources/BuildService.swift:143`) and `BuildArgs.frontend`/`.link` (`EditRunKit/BuildArgs.swift:55,98`) compile the whole module at once.
  - The link step passes no `-F` and no `-framework`.
  - Guests use `@main` with `-parse-as-library`.
  - Phase timings are written to `runDir/result.json`.
  - The cache key `digestSalt` covers the argv.
- **Simulator.** The simulator has no LiveContainer: `StubGuestRuntime` (`Runtime/GuestRuntime.swift:90`) draws a placeholder. `scripts/sim-guest.sh` builds a guest inside the app (`-autorun <sample> -target sim`), then runs it on its own with `simctl install`.

## Decisions (orchestrator, 2026-12-12)

1. **Dispatch lives in a generated `main` inside the guest.** The bootstrap only sets the `OSW_TEST_EVENTS` env var. This makes the test run testable in the simulator without LiveContainer, and dyld loads Testing in the guest. The Phase 1 spec text will be amended to match.
2. **The device trigger waits for Phase 1's first IPA.** The spike ships no throwaway UI. Phase 1's first plan step will be the device-runnable `test` path, so a device NO-GO surfaces before the rest of Phase 1 is built.
3. **"1.5×" means the test build takes at most 1.5× the app build.** Both builds are rebuilt after an edit, with a warm module cache.
4. **"60 MB" means decimal MB** (60×10⁶ B) of extra *download*, not installed size.

## Steps

**0. Setup.**
- Run `df -h /System/Volumes/Data`. Continue only if more than 50 GB will remain free after the job.
- Reuse `work/sim-udid` if it exists. If you have to create a simulator, record its UDID and delete it at the end.
- Create the branch.

**1. Q1: SDK cost.**
- Add `scripts/spike/testing-xip-cost.py`. Import `build_sdk_index.py`'s xip scan and chunk logic; refactor it if needed, but don't copy it.
- Price the out-of-prefix entries as two sets:
  - **Testing:** `Testing.framework/{Testing, Info.plist, Modules/Testing.swiftmodule/arm64-apple-ios.*, Testing.swiftcrossimport/**}`, `_Testing_Foundation.framework/**` and `usr/lib/lib_TestingInterop.dylib`.
  - **XCTest:** XCTest, XCTestCore and libXCTestSwiftSupport, plus their dependencies. This set is only for pricing the fallback.
- For each set, output the file count, installed bytes and **extra download bytes**. Extra download is the summed csize of the chunks the current index doesn't already fetch.
- Check: run it against the pinned xip with the current index unchanged. The baseline `downloadBytes` must equal 308,694,968 before any of the new numbers are trusted.
- Command: `python3 -I scripts/spike/testing-xip-cost.py --xip <path> --index scripts/sdk-index/iphoneos-27.2.json`. The xip is about 2 GB, so check disk space first.
- Stop: if the Testing set's extra download is over 60 MB, that is a hard NO. The report then prices building Testing from the swift-testing 6.4.2 sources and shipping it in the IPA instead.

**2. Q2: macros.**
- Make `scripts/retag-plugins.sh` also collect `plugins/testing/*.dylib`. Keep or flatten the subfolder, whichever matches how `-plugin-path` searches.
- Run `scripts/macro-deps.py` on the retagged `libTestingMacros`. It must report no unresolved imports.
- Add a spike sample named `tests` in `host/Sources/Runner.swift`:
  - The app: a TipSplitter model and a SwiftUI view.
  - The tests, in `Tests/TipTests.swift`, cover:
    - `@Suite`, `@Test`, a parameterized `@Test(arguments:)`, `#expect` and `#require`;
    - one `@MainActor` test that touches a `UIView` and an `@Observable` model;
    - one test that fails on purpose: `#expect(split(10, 3) == [3,3,3])`.
- Check: the frontend step of the build in step 3 shows no plugin-load or expansion errors.
- Stop: if the plugin won't load in-process, or expansion fails because of a skew between Apple's swift-syntax and the open-source 6.4.2 frontend (see `RESULTS.md:292`), that is a hard NO.

**3. Build-mode prototype: `Tests/` compiled into the app module.**
- Add `enum BuildMode { case app, tests(filter: String?) }`. Thread it through `BuildPipeline.run`, then `ProjectStore.snapshotSources` (`ProjectStore.swift:308`), then `BuildArgs`.
- **app mode** leaves out `Tests/**`.
- **tests mode:**
  - Adds `Tests/**` to the build.
  - Frontend flags: `-F <testing dir>` and `-Xfrontend -entry-point-function-name __appwright_app_main`, plus a generated `__AppwrightTestMain.swift`.
  - Link flags: `-F`, `-framework Testing` and `-rpath @executable_path/Frameworks`.
  - Guest assembly copies the 3 Testing items into `Frameworks/`.
- **Generated main** (`@_cdecl("main")`):
  - If `OSW_TEST_EVENTS` is set, resolve `swt_abiv0_getEntryPoint` and call it with a JSON config: the filter, plus verbosity if needed. Write each record as one JSONL line to that path, then exit 0 or 1.
  - Otherwise, call `__appwright_app_main`.
- Before relying on the entry-point flag, confirm the open-source frontend accepts it: `swift-frontend -help-hidden | grep entry-point`.
- **Staging.** `scripts/spike/stage-testing.sh ios|sim` copies the 3 items from local Xcode into `work/dist/testing/<plat>/`. `bundle-resources.sh` puts the simulator copy in the app. The device copy moves into the SDK fetch in Phase 1.
- **Test-first.** Write these in `host/EditRunKit/Tests/EditRunKitTests/BuildArgsTests.swift` and watch each one fail before implementing:
  - app mode never compiles or links anything under `Tests/`;
  - tests mode includes `Tests/` and links Testing;
  - the two modes produce different cache keys.
  - Run them with `cd host/EditRunKit && swift test`.
- Stop for Q3: if compiling against `Testing.swiftinterface` fails, for example on an Apple-only attribute or feature check, or the link fails, and no flag fixes it, that is a hard NO.

**4. Q4a: Mac smoke test with Apple's toolchain.**
- Write `scripts/spike/check-test-events.py` first, and watch it fail on an empty file. It asserts:
  - the expected passed and failed counts;
  - the failing test's name, `file:line`, and expectation text with the captured value `[4,3,3]`;
  - the `@MainActor` test passed;
  - a run filtered to one test reports exactly one test.
- Build with `xcrun -sdk iphonesimulator swiftc`: the sample, `Tests/` and the generated main, with the same flags as step 3.
- Run with `xcrun simctl spawn <udid> <exe>` and `SIMCTL_CHILD_OSW_TEST_EVENTS=…`, then run the checker on the JSONL.
- Stop: if the entry point won't run or emits no events, and `__swiftPMEntryPoint` with `--event-stream-output-path` fails the same way, that is a hard NO.

**5. Simulator e2e on the real in-app pipeline.**
- Build the app with `heavy xcodebuild … -sdk iphonesimulator … build`, run as a background command (`docs/building.md` §7b).
- Add `scripts/sim-tests-e2e.sh`, modelled on `sim-guest.sh`. It:
  - builds with `-autorun tests -target sim -mode tests`;
  - installs the guest with `simctl install`;
  - launches it with `SIMCTL_CHILD_OSW_TEST_EVENTS`, waits for exit, pulls the JSONL and runs `check-test-events.py`;
  - launches the same guest without the env var and takes a screenshot to confirm the app comes up.
- Also do an app-mode build of the same project and confirm the .app contains no Testing symbols and no Testing frameworks.
- Stop: if a step 4 check fails here, that is a hard NO, unless the cause is a missing simulator-only file.

**6. Timing (the GO bar).**
- Run `sim-tests-e2e.sh --timing`: 5 runs per mode, taking the median.
- Before each run, append a comment to `Model.swift` so the source digest changes and the build isn't skipped as reused. The module cache stays warm.
- Metric: compile plus link, from the `result.json` phases.
- GO: median(tests) ≤ 1.5 × median(app).
- Report separately: the first tests build after a cold module cache, and the change in guest size.
- The simulator on the Mac is the proxy. The device ratio is checked in the retest entry.

**7. Device prep (code only, not verified here).**
- Add LiveContainer patch P-1x, using the next free number. It handles request key `oswTestEvents` next to `oswAgentCheck` (`LCBootstrap.m:642`) and runs `setenv("OSW_TEST_EVENTS", <capture dir>/tests-events.jsonl)` before `appMain`. Record it in `PATCHES.md`.
- In test mode, the host skips the 15 s first-scene timeout (`GuestLauncher.swift:42`).

**8. Deliverables.**
- `docs/history/SPIKE-guest-tests.md`, shaped like SPIKE2: Question, Approach, Measure, Kill criteria, Results (one row per question with evidence), Decisions, GO/NO-GO.
- A `work/dist/s15-retest.md` entry, marked as the open risk at GO, to be run on Phase 1's first IPA:
  - the device counts and failure text match the simulator;
  - the app launches normally without test mode;
  - the device build-time ratio is noted.
- Cleanup: shut down and delete only UDIDs this spike created, and remove the xip and scratch DerivedData.

## Risks

- **LiveContainer loading and signing Testing.framework from the guest's `Frameworks/`** is unverified until the device run. No code copies SDK frameworks into a guest today.
- **Chunk granularity.** The download cost may be far above 7–8 MB if the files sit in large chunks we don't fetch yet.
- **Interface compatibility.** `Testing.swiftinterface` was emitted by Apple's swiftlang, and the open-source 6.4.2 frontend has to consume it. The interface has a `@c`/`@_cdecl` feature check.
- **The ABI v0 entry point is SPI.** Pin it to Xcode 27.2 and fail closed in Phase 1.
- **`@MainActor` without UIApplication.** An async main inside a LiveProcess extension may behave differently from the standalone simulator app.
- **Conflicting `@main`.** A `Tests/` file that defines `@main` or top-level code conflicts with the generated main. Phase 1 needs a rule for this.
