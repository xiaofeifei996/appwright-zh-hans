# Plan: Stage 3, edit→run loop

Spec (source of truth): `docs/specs/2026-12-02-edit-run-loop.md`. Background: `docs/history/RESULTS.md` (spikes 1, 2a, 2b), `docs/history/SPIKE2b-run.md`, `notes/livecontainer-research.md`.
Commit after every step. **[heavy-bg]** means run it as `heavy <cmd>` with Bash `run_in_background`. Every step that changes code gets a review dispatch from the orchestrator before the next step depends on it. Bar: fix P0/P1 and anything a real user can hit; record the rest as accepted risks.

## Settled decisions
1. **Logic lives in a local SPM package, `host/EditRunKit`.** It uses Foundation only and supports `platforms: [.iOS(.v17), .macOS(.v14)]`. Tests use Swift Testing and run on the Mac with `swift test --package-path host/EditRunKit`: fast, no simulator, no `heavy`. The app target depends on it through XcodeGen `packages: EditRunKit: {path: EditRunKit}`. There is no app test target today, and we don't add one.
2. **TDD scope.** Test-first for the EditRunKit types:
   - `MachOHash`, `Gate0Verdict`
   - `ProjectStore`, `ModuleName`, `BuildArgs`, `DiagnosticsParser`, `SourcePosition`
   - `AutoLaunch`

   TDD exceptions (noted, not asked): SwiftUI views, the Runestone wrapper, the shim, scripts and glue. These are verified on the simulator.
3. **Fixed build directories.** Each build writes `out.o`/`out` to a fixed directory, `Caches/Build/<key>/`, and then copies them into `Documents/runs/<ts>-<key>/`. Paths that lld or the frontend embed are then the same on every run, and "Share all runs" keeps working unchanged.
4. **Sources are built from a snapshot.** Before each build, `.swift` files are copied to `Caches/Build/<uuid>/src/`. Edits made during a build can't race the frontend's reads. Diagnostics map back to project files by file name.
5. **Frontend flags for projects.**
   - All files are inputs with no `-primary-file`. This is the frontend's whole-module mode; confirm on the Mac with `xcrun swiftc -wmo -### …` and mirror whatever extra flag the driver adds.
   - `-diagnostic-style llvm -no-color-diagnostics`, so every diagnostic is a single `file:line:col: severity: msg` header.
   - `-parse-as-library` unless the project has a `main.swift`.
   - Keep `-in-process-plugin-server-path`, `-plugin-path`, `-module-cache-path` (persistent, warm after the first build) and the spike 2b link flags (`-headerpad_max_install_names`, `-fixup_chains`, `-adhoc_codesign`).
   - Never `-Xllvm`, `-mllvm` or `-print-stats`. `BuildArgs` asserts this.
6. **The spike UI stays** as a "Lab" screen, reached from the project list's toolbar menu. It holds the Gate 0 button, the old sample runner and "Share all runs".

## Step 0: Gate 0, repeated compiles in one process (implement, effort high)
The orchestrator stops after this step until Evan's device result is in.

**Files:**
- `host/EditRunKit/{Package.swift, Sources/EditRunKit/{MachOHash,Gate0Verdict}.swift, Tests/…}`
- `host/Toolchain/ToolchainShim.{h,cpp}`
- `host/Sources/{Runner,App}.swift`, new `host/Sources/Gate0.swift`
- `host/project.yml`, `scripts/sim-gate0.sh`, `scripts/build-device-ipa.sh`

**Failing tests first:**
- `MachOHash.sha256(excludingCodeSignature:)` hashes bytes `[0, LC_CODE_SIGNATURE.dataoff)` and zeroes the `LC_CODE_SIGNATURE` command's `dataoff`/`datasize`. Tests:
  - Two synthetic arm64 Mach-Os that differ only in signature blob bytes hash equal.
  - A one-byte `__text` change hashes differently.
  - With no `LC_CODE_SIGNATURE`, the whole file is hashed.
  - Truncated or non-Mach-O input throws.
- `Gate0Verdict.evaluate([Gate0Run]) -> (pass: Bool, reasons: [String])`. It fails on:
  - any rc ≠ 0
  - any `canRunAgain == false`
  - any `outHash ≠ run 1's`
  - any `footprintAfter[i] − footprintAfter[2] > 50 MiB` for i ≥ 2
  - fewer than N runs recorded (crash)

  One test per rule, plus an all-pass case.

**Shim:**
- `linkMain` stores `r.canRunAgain` in a `std::atomic<bool> gLinkCanRunAgain` (initially true).
- `otc_link` returns a new code, `kLinkerExhausted = 126`, without calling lld once the flag is false.
- New C API: `int otc_link_can_run_again(void)`.
- Leave the `call_once` blocks (lines 48–54 and 83–84) as they are.
- Rebuild **[heavy-bg]**: `heavy scripts/package-toolchain.sh iossim ios`. Check with `nm` that `_otc_link_can_run_again` is exported in both slices.

**Runner:**
- Add `buildDirectory` (decision 3).
- Add `RunResult.footprintAfterBytes`: `Memory.snapshot().physFootprint` read once both stages return.
- Add `RunResult.linkCanRunAgain`, plus `outSHA256` (signature-stripped) and `objectSHA256`.
- Drop the per-run `SpawnProbe` call. The probe stays in the Lab screen only.
- `ledgerPeakFootprintBytes` stays and remains documented as process-lifetime.

**RunModel:** `.done` goes back to `.ready`, which removes the one-run-per-process lock. The "force-quit and reopen" button text goes too.

**Gate 0 harness (`Gate0.swift`):**
- Triggered by the Lab button "Gate 0: 10× macros" or by the launch args `-gate0 <N=10> [-target ios|sim]`. It runs on one detached thread.
- **Run sequence:** clear `ModuleCache-<target>` once, then run the `macros` sample N times: run 1 is cold, runs 2…N are warm. Each run goes through the same `Runner.run` (frontend, then link; packaging off).
- **Per run:**
  - Append one JSON line to `Documents/runs/gate0-<ts>/gate0.jsonl` and `fsync` it: index; frontend/link rc, ms and peak; `canRunAgain`; `outSHA256`; `objectSHA256`; `footprintAfter`; `os_proc_available_memory`.
  - Log the same as one line: `gate0 i/N fe rc=0 412ms pk=96MB | ld rc=0 120ms pk=60MB canRunAgain=1 | out=ab12… o=cd34… | fp=210MB Δrun2=+3MB avail=3300MB`.
- **At the end:**
  - `gate0.json` holds the `Gate0Verdict`, all runs, device model and OS.
  - Logs `GATE0 PASS` or `GATE0 FAIL: <reasons>`.
  - Writes `DONE`.
  - With `-gate0`, then `exit(0)`.
- **On launch**, a `gate0-*` directory without `DONE` logs `gate0 incomplete: last completed run k/N` as crash evidence.
- When out hashes differ, also report whether `objectSHA256` matched, to tell frontend from linker nondeterminism.

**Simulator verification:**
- `cd host && xcodegen generate`
- **[heavy-bg]** `heavy xcodebuild -project host/OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination "id=$(cat work/sim-udid)" -derivedDataPath work/build/dd build`
- `simctl install`, then `scripts/sim-gate0.sh ios`. It launches with `-gate0 10 -target ios`, polls for `DONE`, copies the result to `work/dist/sim-runs/gate0/` and prints the verdict.
- `swift test --package-path host/EditRunKit`

**Device IPA:**
- `scripts/build-device-ipa.sh <tag>` runs `xcodegen generate`, then **[heavy-bg]** archive (`xcodebuild … -sdk iphoneos -configuration Release archive -archivePath work/dist/OnDeviceSwift-<tag>.xcarchive CODE_SIGNING_ALLOWED=NO`), then `scripts/package-ipa.sh`, writing `work/dist/OnDeviceSwift-<tag>-sidestore.ipa`.
- The orchestrator uploads it to Drive and posts it with these steps: install via SideStore, open Lab, tap "Gate 0: 10× macros", wait for `GATE0 …`, then "Share all runs". If the app dies, also send the `.ips` from Settings › Privacy › Analytics.

**Device checkpoint:**
- **PASS on both simulator and device:** continue with step 1.
- **FAIL:** record it in `notes/gate0.md` and report to Evan with the reasons. Wait for his decision before building the rest on the fallback: one build per launch, `exit(0)` only after the IPA has been served, a persisted auto-launch flag, and a local notification.

## Step 1: Project store (implement, effort medium). Runs in parallel with steps 2 and 3.
**Files:** `EditRunKit/Sources/EditRunKit/{Project,ProjectStore}.swift` and tests. The root URL and the UUID/date providers are injected; tests use a temp dir.

**Failing tests first (one each):**
- `create(name:)` writes `Projects/<uuid>/project.json` with:
  - name and display name
  - bundle ID `studio.blackpaw.guest.p<first 8 hex of uuid, lowercased>`
  - file order `["App.swift", "ContentView.swift"]`
  - the template files beside it. The template compiles: `@main struct …: App` plus `ContentView` with `@State`.
- `list()` returns projects sorted by name and skips directories with a missing or corrupt `project.json` (the skip is reported, not thrown).
- `rename` keeps the UUID and bundle ID. Trimmed empty names are rejected.
- `delete` removes the directory.
- File operations: add, rename and delete keep `fileOrder` in sync. Rejected file names:
  - not ending `.swift`
  - containing `/`, `..`, a leading `.` or a control character
  - duplicates, case-insensitively

  Deleting the last file is allowed, but such a project then fails to build with a clear error.
- `load` reconciles: `.swift` files on disk but not in `fileOrder` are appended, and missing entries are dropped.
- `write(file:contents:)` is atomic. `snapshotSources(to:)` copies the files in `fileOrder` order.
- `lastBuild` round-trips through `last-build.json`, which `list()` and the reconcile step ignore.

## Step 2: Build arguments and diagnostics (implement, effort medium). Runs in parallel with steps 1 and 3.
**Files:** `EditRunKit/Sources/EditRunKit/{ModuleName,BuildArgs,DiagnosticsParser,SourcePosition}.swift` and tests.

**Failing tests first:**
- `ModuleName.derive(projectName:reserved:)`:
  - non-identifier characters are dropped and words are CamelCased
  - empty or digit-leading names get an `App` prefix
  - names in `reserved` (SDK module names, read from the slice's `System/Library/Frameworks` and `usr/lib/swift`) get an `App` suffix, so `SwiftUI` becomes `SwiftUIApp`
- `BuildArgs.frontend(…)` and `.link(…)`:
  - inputs in file order, with no `-primary-file`
  - `-parse-as-library` toggled by `main.swift`
  - the diagnostic flags and the plugin/link flags from decision 5
  - never `-Xllvm`, `-mllvm` or `-print-stats`
  - zero files throws `noSources`
- `DiagnosticsParser.parse(log:snapshotDir:)` returns `[Diagnostic(file?, line, column, severity, message)]`. Cases:
  - error and warning
  - a message containing colons
  - a path with spaces
  - `<unknown>:0: error:` (no file)
  - diagnostics in SDK `.swiftinterface` files are kept with `file == nil` and the path in the message
  - `note:` lines attach to the preceding diagnostic
  - other log noise is ignored
  - duplicates are collapsed
- `SourcePosition.utf16Range(text:line:column:)` takes 1-based line/column, where the column counts UTF-8 bytes, and returns an `NSRange`. Cases: ASCII, a line with emoji or accented characters, and out-of-range input clamped to the line end.

## Step 3: Auto-launch state machine (implement, effort medium). Runs in parallel with steps 1 and 2.
**File:** `EditRunKit/Sources/EditRunKit/AutoLaunch.swift`. A pure reducer: `(State, Event) -> (State, [Effect])`. The time comes inside events.

- **States:** `idle`, `armed(bundleId, at)`, `armedSawBackground(bundleId, at)`.
- **Events:** `arm(bundleId, now)`, `scenePhase(.background|.inactive|.active, now)`, `cancel`.
- **Effects:** `.openLaunch(bundleName: "<id>.app")`, `.log(String)`.

**Failing tests first:**
- arm, then background, then active within 60 s: one `openLaunch`, then `idle`.
- arm, then active without a background first (for example a system "Open in LiveContainer?" alert): no launch, still armed.
- active after more than 60 s: `log("expired")`, then `idle`.
- Re-arming replaces the previous bundle ID.
- A second active after firing does nothing.
- Every transition emits a `.log`.

## Step 4: Runestone and the Tree-sitter Swift grammar (implement, effort medium). Starts after step 0.
**`host/project.yml`:**
```yaml
packages:
  EditRunKit: { path: EditRunKit }
  Runestone: { url: https://github.com/simonbs/Runestone, exactVersion: <latest 0.5.x> }
  TreeSitterLanguages: { url: https://github.com/simonbs/TreeSitterLanguages, exactVersion: <latest> }
```
The target depends on `EditRunKit`, `Runestone`, and `TreeSitterLanguages` with product `TreeSitterSwiftRunestone`. Confirm the product names in each `Package.swift`. Link only the Swift grammar. Commit `Package.resolved`.

**Static-linking and runtime checks, recorded in `notes/stage3-linking.md`:**
1. SPM products link statically into the app executable. `Frameworks/` must contain exactly the 28 re-tagged macro dylibs from spike 2a: no `Runestone.framework` and no `libswift*.dylib`. Keep `ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO`.
2. **One Swift runtime.**
   - `otool -L` on the app binary lists only `/usr/lib/swift/libswift*.dylib` and no `@rpath/libswift*`.
   - At launch, the simulator logs `_dyld_image_count` entries matching `libswiftCore`. The count must be 1, as in spike 2a.
   - No `objc: Class … is implemented in both` lines in the simulator console.
3. **No symbol clashes.** `nm -gU` of `libToolchainKit.a` shows no `_ts_*` symbols, so tree-sitter's C runtime can't clash with LLVM/clang/swift.
4. **Rule:** nothing in the app's package graph may depend on swift-syntax. The embedded Apple `CompilerSwiftSyntax` dylibs and our static `_CompilerSwiftSyntax` already coexist. A third copy risks duplicate type metadata. Check `Package.resolved` for it.
5. Record the app binary size before and after (`size -m`).

**Verification:** the simulator build **[heavy-bg]**, then a throwaway Lab row that shows a Runestone `TextView` with Swift highlighting. Take a screenshot.

## Step 5: Build pipeline (implement, effort high). After steps 1 and 2.
**Files:**
- new `host/Sources/{BuildService,BuildPhaseTimer}.swift`
- `GuestPackager.swift` is generalized to `GuestSpec(name, bundleId, displayName, buildNumber, target)`. The sample path maps onto it, so the Lab keeps working.
- `Runner.swift` shares the stage/footprint helpers.

**Behavior:**
- `BuildService` is an actor. A second `build` call while one is running returns `.busy`; it doesn't queue.
- **Sequence:**
  1. Save: the caller awaits `ProjectStore` flush.
  2. Snapshot.
  3. Frontend.
  4. Parse diagnostics. On errors, stop: no link, no handoff.
  5. Link. Refuse when `otc_link_can_run_again() == 0`; the UI shows "Restart the app to build again".
  6. Package with the fixed bundle ID from `project.json` and display name `<name> #<n>`.
  7. Return `BuildOutcome { phases: [frontend, link, package] ms, diagnostics, guest?, footprintBefore/After, runDir }`.
- Persist `lastBuild` per project.
- Write the run's `log.txt` and `result.json` under `Documents/runs/<ts>-<module>/`.
- The serve-phase time is recorded by step 6 into the same `result.json`.
- **Glue:** no new unit tests. The logic is covered by steps 1 and 2.

**Verification:** on the simulator, an `-e2e` launch arg (step 8) builds the template project. The sim guest is checked with `scripts/sim-guest.sh`, as in spike 2b.

## Step 6: Run handoff and auto-launch (implement, effort medium). After steps 3 and 5.
**Files:** `Handoff.swift` and a new `host/Sources/AutoLaunchController.swift`.
- On a successful build, `HandoffController.runInLiveContainer()` runs. `serve ms` runs from the open until "IPA served".
- After the install URL is opened, `AutoLaunch.arm(bundleId)` is called.
- `scenePhase` changes feed the reducer. `.openLaunch` calls the existing `launchInLiveContainer()`.
- Every effect `.log` and every handoff event goes to the build's run log through `HandoffLog`.
- **Simulator:** LiveContainer is absent, so check the logged install and launch URLs and the `canOpenURL=false` lines. Add a test that `launchURL(bundleName:)` uses the `<id>.app` form; it already exists, so extend it if needed.

## Step 7: Editor UI (implement.design, effort high). Can start once step 4 lands, using EditRunKit types and a stub `BuildService`.
**Files:**
- `host/Sources/UI/{ProjectListView,ProjectView,FileListView,CodeEditorView,DiagnosticsView,BuildStatusView,LabView}.swift`
- `App.swift` becomes the root `NavigationStack`.

**Screens:**
- **Project list:** create, rename and delete with a confirmation. Toolbar menu: Lab, Share all runs.
- **Project screen:**
  - File list (add, rename, delete, reorder) plus a Runestone editor (`UIViewRepresentable` over `TextView`: line numbers, Swift highlighting, monospaced font, light and dark theme).
  - Toolbar: **Build & Run**, disabled while a build runs, with progress per phase.
  - Autosave: debounced on edit, and flushed and awaited before every build.
- **Diagnostics:** an inline list under the editor. Tapping one opens its file, scrolls to the line with `goToLine`, selects `SourcePosition.utf16Range` and adds a `highlightedRanges` entry, red for errors and yellow for warnings. Highlights clear on the next build.
- **Status:**
  - a compact log: frontend, link, package and serve ms
  - the last result per project (✓/✗, time, error count)
  - the footprint delta for this build
  - the build count in this process

TDD exception: UI. Verification is simulator screenshots of the list, editor, an error state and the status view, light and dark. The orchestrator posts them to Evan.

## Step 8: Scripted simulator scenario (implement, effort medium). After steps 5–7.
**Harness:** the `-e2e` launch arg runs the spec's simulator script through the same model APIs the UI uses. It needs no UI driving:
1. Create "E2E Demo" from the template and build.
2. Insert `let x: Int = "s"` into ContentView and build. Expect one error with file ContentView.swift and the right line, and no guest packaged.
3. Fix it and build.
4. Change a `Text` string and build 5 times.

It writes `Documents/e2e/e2e.json` with each build's rc, diagnostics, per-phase ms, footprint before and after, the handoff URL logged, and the verdict. Then `DONE`.

**Script:** `scripts/sim-e2e.sh` launches the app, polls, copies to `work/dist/sim-runs/e2e/`, prints the verdict, and takes `simctl io screenshot` captures of the error state and the final state (the harness pauses briefly at those points via `-e2e-hold`).

**Pass:** 7 or more builds in one process; the error is caught and mapped; no handoff after the failed build; footprint within 50 MiB of build 2.

## Step 9: Integration gate and device IPA (orchestrator)
- Full `swift test --package-path host/EditRunKit`, a simulator build **[heavy-bg]**, `scripts/sim-gate0.sh ios`, `scripts/sim-e2e.sh`, and a final review of `git diff <step0-base>..HEAD`.
- `scripts/build-device-ipa.sh stage3` **[heavy-bg]**, then Drive.
- Steps for Evan (LC nightly ≥ 2026-11-27, JIT-less, SideStore cert imported):
  1. Create a project.
  2. Build & Run.
  3. Edit and repeat 5 times.
  4. Report taps per iteration, whether a Replace prompt appears, and whether auto-launch fires.
  5. Send "Share all runs".
- Wait for his report.

## Step 10: docs/history/RESULTS.md "Stage 3" (implement, effort low). After Evan's report.
Contents:
- the Gate 0 verdict on simulator and device, with the footprint table over 10 builds
- taps per iteration
- per-iteration time from edit to guest UI, using run logs plus Evan's eye
- the bundle-ID mode verdict: fixed, or a switch to per-build if Replace is friction (any switch is a follow-up, not part of this plan)
- risks

## Order and parallelism
0, then the **checkpoint**, then 1 ∥ 2 ∥ 3 ∥ 4, then 5 (needs 1 and 2), then 6 (needs 3 and 5). Step 7 starts after 4 and integrates after 6. Then 8, 9, 10.

Heavy work: the toolchain repackaging in step 0, and every simulator build and device archive.

## Risks
- **Gate 0 unknowns:** Swift-side SIL pass statics, the state of Apple's closed in-process plugin server across sessions, and malloc growth. The verdict rules catch all three; there is no mitigation before evidence.
  - Growth with no crash means memory isn't returned between runs. Report the slope; don't patch it.
- **`canRunAgain` is informational.** lld only reports false under `CrashRecoveryContext`, which the shim doesn't enable, so the `otc_link_can_run_again` check and the Gate 0 rule can't fire today. Don't enable crash recovery to change that without a decision.
- **Nondeterministic output** that isn't caused by state: decision 3 removes path differences. If `out.o` is identical but `out` differs, it's lld-side; if `out.o` differs, frontend-side. Report which, and don't hand-patch.
- **A frontend crash still kills the app.** A fatal error in-process is process-wide, as in spikes 1/2a. Mitigation is the `fsync`ed log only. Isolation is out of scope.
- **The first build per install is cold** (8–21 s, ~900 MB). The bundle path changes on each install, which invalidates the cache. The module cache is out of scope; this is expected.
- **Fallback interplay:** if Gate 0 fails, `exit(0)` must wait for "IPA served", and the auto-launch flag must be persisted. That's covered in the fallback report, not built here.
- **SDK module-name collisions** are handled by `ModuleName`; a guest named like an SDK module would otherwise fail confusingly.

## Open questions (answered by the device run, no decision needed now)
1. Does LC return to our app by itself after install, or does Evan switch back by hand? That decides whether 1 tap per iteration is reachable.
2. Does the fixed-ID Replace prompt appear on reinstall? This was unmeasured in spike 2b.
3. Does lld ever report `canRunAgain == false` outside a crash? Only the gate logs will show.
