# Plan: multiple iOS SDKs

This plan implements `docs/specs/2026-12-14-multiple-sdks.md`. Where the two disagree, the spec wins. I checked every starting point in the brief against the code.

## Where the code differs from the brief

- **The SDK-index automation parses `SDKCatalog.swift` as text.**
  - `scripts/sdk-index/pins.py` only finds `static let <name> = Pin(...)` literals, with names fixed to `iphoneos|testing`.
  - `scripts/bundle-resources.sh:26` runs `pins.py resources` to decide which index JSONs go into the app.
  - `open_pr.py:253` runs `pins.py update iphoneos`, which overwrites the single pin.
  - If the catalog becomes a list, `resources` silently bundles nothing and the automation would replace 27.2 instead of adding to it. A Python step is needed (Step 1).
- **The Apple session belongs to one model.** `SDKSetupModel` owns a private `InMemoryAppleSession`, the sign-in, file-picker and setup-sheet flags, one `installer`, and one `phase`. With several versions, one shared session and those flags have to sit above the per-version state.
- **The slice zip doesn't state a version by itself.** Every slice includes `SDKSettings.json` (`make-sdk-slice.py:27` `ALWAYS`). "The version the slice declares" means reading `Version` from that entry before choosing an index.
- **The simulator ignores the project's SDK.** Sim builds use the bundled, unpinned `iphonesimulator` SDK (`SDKLocator.status` has no pin for it). So the project's `sdkVersion` affects device builds only, and only a device build can confirm "both build" (Risk 1).
- **More hard-coded uses of the old single pin:**
  - `SDKProblem.version` (`SDKProblem.swift:18`)
  - `Sources/SDKFetchE2E/main.swift:34`
  - `SettingsDemo.swift:101,152`
  - `IOSSDKView.swift:75,101`
  - `SDKSetupModel+Live.swift:9`
  - `detect.py --pinned-sdk-version`
- **Five module-cache users:**
  - `BuildService.swift:187`
  - `Runner.swift:133`
  - `Gate0.swift:72`
  - `FrameworkProbeRunner.swift:74`
  - `FrameworksE2E.swift:68`
- **A missing SDK is already a failure.** `BuildService` returns `.setupFailed` with `sdkMissingMessage` when `buildEnvironment` throws (`:190`).
- **The Run button can't reach the new prompt today.** `ProjectView.canRun` requires `sdk.isBuildAvailable` (`:275`). If that gate stays, the missing-SDK prompt never appears.

## How to run things

- **Tests:** Swift Testing in `host/EditRunKit/Tests/EditRunKitTests/`. There is no host test target, so logic goes in EditRunKit and `host/Sources` only wires it up.
- **Targeted run:** `cd host/EditRunKit && swift test --filter <Suite>`.
- **Python:** `python3 -I -m unittest scripts/sdk-index/test_<x>.py`.
- **Sim build** (pattern from `scripts/sim-package-build.sh`), run in the background:
  ```
  (cd host && xcodegen generate) && (cd host && heavy xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination "id=$(cat ../work/sim-udid)" -derivedDataPath "$DD" build)
  ```
- **Screens:** `scripts/sim-sdk-screens.sh` and `scripts/sim-build-settings-screens.sh`, which use the `-settings-demo` and `-ui-demo` scenes.

---

## Dispatch A: EditRunKit core and catalog tooling (`implement`, effort high)

Effort is high because this code installs and deletes SDK files and decides project data. Step 1 (Python) can run in parallel with Steps 2–9; all other steps run in order.

### Step 1: catalog list in Swift and in `pins.py`

**Files:**
- `SDK/Index/SDKCatalog.swift`
- `scripts/sdk-index/pins.py`, `open_pr.py`, `detect.py`
- `test_pins.py`, `test_open_pr.py`, `test_detect.py`

**Swift:**
- `public static let iphoneos: [Pin] = [ Pin(...27.2...) ]`, newest first, each entry a literal in the same shape as today.
- `public static func pin(sdkName:version:) -> Pin?`.
- `newest(sdkName:)`.
- `public struct Catalog: Sendable { let pins: [Pin] }`, injected wherever the catalog is read, so DEBUG builds and tests can add entries. `Catalog.bundled` wraps the static list.
- Remove `pin(for:)`.

**Python (`pins.py`):**
- Parse a list of `Pin(` literals in `static let iphoneos: [Pin] = [...]`, plus the optional `static let testing = Pin(...)`.
- `read` returns `{"iphoneos": [...], "testing": ...}`.
- `resources` prints every entry.
- New `add` inserts a pin newest-first (numeric sort), or replaces the entry with the same version.
- Keep fail-closed: any `Pin(` it can't parse is still an error.

**Python (other scripts):**
- `open_pr.py` calls `add`.
- `_differs_from_main` becomes "is this version and hash missing from main's list".
- `detect.py` defaults to the newest entry.

**Failing tests first:**
- Swift `SDKCatalogTests`:
  - lookup by version
  - unknown version → nil
  - `newest` gives the highest version numerically (27.10 > 27.9)
  - the list is in order
- Python:
  - `resources` lists every entry
  - `add` of 27.3 keeps 27.2 and puts 27.3 first
  - `add` of an existing version replaces it
  - an unparseable entry fails and leaves the file untouched
  - `open_pr` plans an `add`

**Verify:**
- `swift test --filter SDKCatalogTests`
- `python3 -I -m unittest scripts/sdk-index/test_pins.py scripts/sdk-index/test_open_pr.py scripts/sdk-index/test_detect.py`

### Step 2: locator reports per version

**Files:** `SDK/SDKLocator.swift`.
- `status(sdkName:version:) -> Status` checks `iphoneos-<v>/` against that version's pin, using the manifest's version and hash. A hash mismatch gives `.outdated`.
- `installedVersions(sdkName:) -> [String]`: cataloged and manifest-valid, newest first.
- `sdkPath(sdkName:version:)` and `sdkVersion(sdkName:version:)`.
- The bundled dev SDK (`SDK/iphoneos`) counts as installed for the `Version` in its `SDKSettings.json`.
- Unpinned names (the simulator SDK) work as today.
- The locator takes a `Catalog` instead of the `pin` closure.

**Failing tests first:** extend the locator tests, using a temp dir and the `SDKFixture` manifests.
- 27.2 and a fake 27.3 both report installed.
- Version A installed and B missing → per-version status.
- Hash mismatch → outdated.
- An uncataloged `iphoneos-26.0/` isn't listed.
- The bundled SDK maps to its `SDKSettings` version.
- The simulator SDK is unchanged.

**Verify:** `swift test --filter SDKLocator`

### Step 3: side-by-side install and per-version delete

**Files:**
- `SDK/Install/StagingArea.swift`: remove `removeOtherVersions`.
- `SDK/Install/SDKInstaller.swift`:
  - `finish` no longer calls it.
  - `delete()` trashes only its own version (unchanged otherwise).
  - `ToolchainGate` behaviour stays the same.

**Failing tests first (`SDKInstallerTests`, `StagingAreaTests`):**
- Install 27.2, then install the fake 27.3 → both directories and manifests exist (the spec's named case).
- Deleting 27.3 leaves 27.2.
- Delete while the gate is busy throws `buildInProgress` and touches nothing.
- A staging directory for another version survives a commit.
- The storage check uses only the remaining bytes of the version being downloaded.
- Delete the old `removeOtherVersions` test.

**Verify:** `swift test --filter "SDKInstaller|StagingArea"`

### Step 4: the global default preference

**Files:** new `SDK/SDKDefaults.swift`, following the injected-`UserDefaults` pattern in `WelcomeFlow`/`AgentSettingsModel`.
- Pure `effectiveDefault(stored:installed:catalog:) -> String`:
  - the stored version if it's installed;
  - else the newest installed;
  - else the newest catalog version.
- `setDefault(_:)` rejects a version that isn't installed.

**Failing tests first:**
- Nothing installed → newest catalog version.
- Stored version installed → stored version.
- Stored version deleted → newest installed.
- Only installed version deleted → newest catalog version.
- `setDefault` of a version that isn't installed is refused.

**Verify:** `swift test --filter SDKDefaults`

### Step 5: the SDK library model, one `SDKSetupModel` per version

**Files:**
- `SDK/SDKSetupModel.swift`: becomes one version's state.
  - It takes a `Pin` and an injected `AppleSessionProvider`.
  - Its `phase`, pause/resume/cancel, installer and progress logic stay unchanged.
- New `SDK/SDKLibrary.swift` (`@MainActor @Observable`), which owns:
  - the `Catalog`
  - one entry per pin
  - the shared `InMemoryAppleSession`
  - `isSigningIn`, `isChoosingFile`, `isPresentingSetup`, `isBuildRunning`
  - `SDKDefaults`
  - an injected `projectsUsing: (String) -> [String]`

**Library API:**
- `entries`
- `defaultVersion`
- `makeDefault(v)`
- `download(v)`: if signed out, signs in, then starts `v`.
- `delete(v) throws(SDKDeleteRefusal)` with `.isDefault` ("Choose another default first") or `.buildInProgress`.
- `usedBy(v) -> [String]`
- `isInstalled(v)`
- `offerSetupIfNeeded()`: presents setup when no SDK is installed.
- `importChosen`
- `emptyTrashIfIdle`
- `buildRunningChanged`

**Import:**
- Read `SDKSettings.json` from the zip with `ZipReader`, map its version to a pin, and import into that version's entry.
- A version that isn't in the catalog gets the new `SDKImportError.unsupportedVersion(String)`.
- `SDKProblem` takes the version as a parameter instead of `SDKCatalog.iphoneos`. Add a message for the new case: "This version of Appwright can't use the iOS <v> SDK."

**Failing tests first:** extend `SDKSetupModelTests`, add `SDKLibraryTests` and `SliceZipImporterTests`.
- Two versions download independently, with independent progress.
- One sign-in serves both downloads.
- Deleting the default is refused.
- Deleting while locked sets `isBuildRunning`.
- `usedBy` passes through.
- A slice with 27.2 settings installs into 27.2.
- A slice with an unknown version fails with `unsupportedVersion`.
- `offerSetupIfNeeded` stays quiet when any version is installed.

**Verify:** `swift test --filter "SDKSetupModel|SDKLibrary|SliceZip|SDKProblem"`

### Step 6: `BuildSettings.sdkVersion`, snapshot on create, store queries

**`BuildSettings.swift`:**
- `sdkVersion: String`, decoded as `decodeIfPresent ?? BuildSettings.legacySDKVersion`, where `legacySDKVersion = "27.2"`.
- `.default` uses the legacy value.
- `summary` adds "iOS <v> SDK", which reaches the agent prompt and the "Build settings changed" note.
- `withSDKVersion(_:)` for immutable updates.
- `Key` gets no new case.

**`ProjectStore.swift`:**
- `init` takes `defaultSDKVersion: @escaping () -> String` (default: the legacy value), and `create` writes it into `build`.
- `projects(usingSDK:) -> [Project]`.

**Failing tests first (`BuildSettingsTests`, `ProjectStoreTests`):**
- An old manifest with no `sdkVersion`, or with no `build` at all, decodes to "27.2".
- Encode/decode round-trips.
- `create` snapshots the injected default.
- Changing the default afterwards leaves existing projects alone.
- `projects(usingSDK:)` returns exactly the matches.

**Verify:** `swift test --filter "BuildSettings|ProjectStore"`

### Step 7: import sanitizing

**Files:** `Import/ImportMapper.swift`, `ImportMapper+BestEffort.swift`.
- `sanitized` keeps an `sdkVersion` matching `^\d+(\.\d+){0,2}$`. Anything else becomes the default, with a line in the report.
- A best-effort import (no manifest) is a new project, so it takes the injected default through the import context.

**Failing tests first:**
- "27.3" and "28" are kept.
- "27.2.1.4", "x", "" and "../" are replaced and reported.
- A best-effort import gets the default.
- An uninstalled but valid version imports unchanged.

**Verify:** `swift test --filter ImportMapper`

### Step 8: missing-SDK resolution and module-cache path

**New `SDK/MissingSDKPrompt.swift`:**
- Pure `resolve(projectVersion:installed:catalog:defaultVersion:) -> MissingSDKPrompt?`.
- Returns nil when the project's SDK is installed.
- Otherwise returns title "This project uses the iOS <v> SDK" and actions:
  - `.download(v)` only when `v` is in the catalog;
  - `.useDefault(d)` unless `d == v`;
  - for an uncataloged `v`, the message "This version of Appwright can't download that SDK".
- `apply(.useDefault, to: BuildSettings)` returns the settings with `d` written in.

**New `Build/ModuleCachePath.swift`:** `url(caches:target:sdkVersion:)` returns `caches/ModuleCache-<target>-<sdkVersion>`.

**Failing tests first:**
- Installed → nil.
- Cataloged and missing → two actions.
- Uncataloged → `useDefault` only, plus the message.
- `d == v` → download only.
- `apply` writes the default.
- The cache path contains the version, and two versions give different paths.

**Verify:** `swift test --filter "MissingSDK|ModuleCachePath"`

### Step 9: agent prompt and tool

**Files:**
- `Agent/AgentTools.swift:413`: before the `Key(rawValue:)` guard, reject `sdk_version`, `sdkVersion` and `sdk` with: "The iOS SDK can't be changed by the agent. Ask the user to change it in Build Settings; it may need a download they approve."
- `Agent/AgentPrompt.swift:44`: picks up the SDK through `summary`. Leave the tool's `allowedValues` unchanged.

**Failing tests first:**
- `SetBuildSettingToolTests`: `sdk_version` → error containing "Build Settings".
- `AgentPromptTests`: the prompt contains "iOS 27.2 SDK".
- Any snapshot of the prompt text: update it.

**Verify:** `swift test --filter "SetBuildSetting|AgentPrompt|ToolValidator"`

---

## Dispatch B: host build path (`implement`, effort medium)

This runs after A. It can run in parallel with C. B owns `BuildService`, `Runner`, `Gate0`, `Framework*`, `ProjectBuildModel`, `SDKFetchE2E` and `App.swift` wiring. C does not touch these files.

### Step 10: build uses the project's SDK

**`BuildService.swift`:**
- Device target, project SDK not installed (checked through `MissingSDKPrompt.resolve`): return a new `BuildStatus.sdkMissing` before snapshotting, with the version in the outcome and message. The agent's `build` tool gets this text.
- `buildEnvironment(moduleCache:sdkVersion:)`.
- `resolvedTarget(sdkVersion:)` → `GuestTarget.resolve(..., sdkVersion: project.build.sdkVersion)` on device.
- The module cache uses `ModuleCachePath` with `env.sdkVersion`.
- `reservedModuleNames(sdkPath:)` reads the project's SDK.
- `isSDKInstalled` becomes "any version installed".

**`ToolchainLayout.swift`:** `environment` and `resolveTarget` take `sdkVersion: String?` and pass it to the locator on device.

**Other call sites:**
- `Runner.swift:133–141`, `Gate0.swift:72`, `FrameworkProbeRunner.swift:74`, `FrameworksE2E.swift:68` use the default version and `ModuleCachePath`.
- `ProjectListView.swift:140`, `AgentKit.swift:123–125` pass the project's version.
- `SDKFetchE2E` takes an optional `--version` (default: newest).

**Failing tests first:** extend `BuildEnvTests` and `GuestTargetTests`.
- `environment` with 27.3 installed and selected points at `iphoneos-27.3`.
- A version that isn't installed throws `notInstalled`.
- The package cache key differs between versions (`PackageBuildPlanTests`).

**Verify:**
- `swift test --filter "BuildEnv|GuestTarget|PackageBuildPlan"`
- `rg -n 'ModuleCache-\\\(' host/Sources` only matches through `ModuleCachePath`.

### Step 11: wiring and the missing-SDK sheet

**Files:**
- `SDKSetupModel+Live.swift` → `SDKLibrary.live`: one `SDKIndexLoader` per pin, `resourceName` per pin.
- `App.swift:54–68,120–122`: pass the library into the environment. `ToolchainLock.onChange` stays wired. `ProjectStore` gets `defaultSDKVersion` and `projectsUsing`.
- `ProjectBuildModel.swift:104`: surfaces `.sdkMissing` as a prompt.
- `ProjectView.swift`:
  - presents the new `UI/SDK/MissingSDKSheet.swift`, styled like `SDKMissingNotice`;
  - Download calls `library.download(v)`;
  - "Use <d> for this project" calls `setBuildSettings(apply(...))`;
  - `canRun` drops the `isBuildAvailable` gate on device, so the prompt can be reached;
  - the "Get the iOS SDK" strip stays when no SDK is installed.

**DEBUG fake second pin:**
- `-fake-sdk-pin` (`DebugLaunch`, `#if DEBUG`) adds `Pin(iphoneos, "27.1", sha256(bundled fake index), "iphoneos-27.1-fake")` to the `Catalog`.
- `bundle-resources.sh` writes that index only when `CONFIGURATION=Debug`: `scripts/sdk-index/make_fake_pin.py` copies the 27.2 index with `sdkVersion` set to 27.1, so the real xip serves it.
- Test-first for the generator: `test_make_fake_pin.py` checks the version is rewritten and nothing else changes.

**Verify:**
- Sim build.
- Launch with `-fake-sdk-pin` and check that the catalog lists 2 versions (Settings).
- Run the template project with defaults through `scripts/sim-run.sh` (sim SDK).

---

## Dispatch C: UI (`implement`, effort medium)

This runs after A, in parallel with B. It is UI styling, so it's exempt from TDD.

### Step 12: screens

**Settings → iOS SDKs:** `UI/SDK/IOSSDKView.swift` becomes a list over `library.entries`.
- Each row shows: the version; its state (installed size / not installed / downloading with progress and Pause / failed with Retry); Download or Delete.
- The default row shows a checkmark. "Make default" is a swipe or context action on installed rows.
- Delete confirms with "Used by N projects: …". On the default row it shows "Choose another default first".
- "Import from a Mac" stays.
- The copy at `:75` and `:101` names the version each row or slice is for.

**Project → Build Settings:** `UI/Project/BuildSettingsView.swift` gains an "iOS SDK" section.
- A Picker of installed versions, plus catalog versions shown with a download badge. Picking one of those starts the download (Open question 2).
- The Minimum iOS row resolves against the chosen SDK.
- The section is disabled while the agent works, like the others.

**Other files:**
- `SDKSetupSheet.swift` and `WelcomeSheet.swift` offer `library.defaultVersion` only.
- `SigningRuntimeView.swift:55` summary row.

**Demo scenes (`SettingsDemo.swift`):**
- `sdk-list`: one installed (the default), one not installed, one downloading, using injected pins.
- `sdk-delete-used`.
- `build-settings-sdk`.
- `sdk-missing-project` and `sdk-missing-uncataloged`.

**Scripts:** add the scenes to `sim-sdk-screens.sh` and `sim-build-settings-screens.sh`.

**Verify:**
- Run both scripts for light, dark and AX5.
- Inspect every PNG for truncation at AX5, badge contrast in dark mode and footer wrapping before it reaches Evan (memory: "Inspect screenshots before posting").

---

## Orchestrator

### Step 13: fresh-context review
Run `review` on `git diff main...HEAD`.

Severity bar:
- P0/P1
- anything that deletes or orphans an installed SDK
- a project that silently builds against the wrong SDK
- a pins.py change that bundles no index
- a default that isn't installed
- a prompt with an action that can't succeed

### Step 14: integration gate
1. Check `uptime` (≤ about 30). Then run in the background:
   - `cd host/EditRunKit && heavy swift test`
   - `python3 -I -m unittest discover -s scripts/sdk-index`
2. Sim build. Run the screen scripts. Run the sim smoke test.
3. Clean up: shut down only the UDIDs you booted, and remove `$DD`.
4. Append the device acceptance checks to `work/dist/s15-retest.md`, for a DEBUG build with `-fake-sdk-pin`:
   - [ ] install 27.2 and 27.1-fake side by side
   - [ ] set one project to each; both build and run
   - [ ] delete 27.1-fake: its project shows the prompt, and the 27.2 project still builds
   - [ ] "Use 27.2 for this project" builds
   - [ ] deleting the default is refused
   - [ ] the delete dialog lists the projects that use the SDK
   - [ ] a fresh install's welcome offers only 27.2
   - [ ] a project created before this update builds unchanged on 27.2
   - [ ] the agent's `set_build_setting sdk_version` is refused

---

## Risks and open questions

1. **Acceptance is device-only.** The simulator always compiles against the bundled sim SDK, so "both build" (spec Testing) can only be confirmed on a phone. That goes on Evan's batch device list, not the sim gate. The sim covers install, prompt and UI.
2. **Does choosing a not-installed SDK in Build Settings also set the project?** The spec only says "starts the download". **Recommendation:** set it and start the download, so the Min iOS label follows the choice (spec UI). If the download fails, the next build shows the prompt.
3. **"Use <default>" when the default isn't installed.** If nothing is installed, the default is the newest catalog version, which isn't installed either. The plan hides the action when the default equals the project's version. Otherwise it's offered, and the build then prompts for the download. Confirm.
4. **Changing the automation from replace to add (Step 1) isn't written in the spec, but it's needed.** Without it the first SDK bump PR would drop 27.2 from the catalog, and every 27.2 install would show as outdated. The orchestrator should confirm this belongs in this change. Also, nothing removes old catalog entries after a compiler bump; per the spec that's for when the toolchain bump lands.
5. **Old `ModuleCache-<target>` directories are left on the phone (hundreds of MB).** The spec says nothing about cleaning them up. Leave them, or delete them once at launch: a one-line follow-up for Evan to decide.
6. **The agent's view of a missing SDK.** An agent build on a missing SDK gets the `.sdkMissing` text and no sheet. The spec doesn't say whether the sheet should also appear when the agent's build hits it. The plan leaves it text-only.
7. **`Catalog` is injected in several places** (locator, library, live wiring and the DEBUG pin). Construct it once in `App`, so the DEBUG pin can't be missing from one consumer.

I did all lookups directly and dispatched no subagents. Nothing is still running.

## Orchestrator decisions (2026-12-14)

- Q2: picking a not-installed SDK in Build Settings sets it on the project and starts the download.
- Q3: accepted as written (hide "Use <d>" when d == v; otherwise offer it).
- Q4: in scope. The automation adds a catalog entry instead of replacing it (pins.py `add`).
  Pruning old entries waits for the toolchain bump.
- Q5: delete legacy `caches/ModuleCache-<target>` directories once at launch (no SDK version
  in the name). It's a small cleanup in Dispatch B, Step 11, test-first on the path matcher.
- Q6: an agent build on a missing SDK gets the text only.
- Q7: construct `Catalog` once in `App` and inject it everywhere.

