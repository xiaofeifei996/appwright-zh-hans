# Plan: per-app build settings

Plan for `docs/specs/2026-12-10-per-app-build-settings.md`, which wins wherever the two disagree. I checked every starting point in the brief against the code.

The code differs from the brief in three places:

- **Three more copies of the deployment target or SDK version.** `RunConfig.sdkVersion = "27.2"` is hard-coded at `host/Sources/Runner.swift:23`. `BuildService.swift:374` passes `RunConfig.minOS`/`RunConfig.sdkVersion` into `ToolchainLayout.environment`. `GuestPackager.swift:83` writes `MinimumOSVersion: RunConfig.minOS`.
- **There's no separate cache type.** The incremental cache is `SourceDigest` + `BuildReuse` (`EditRunKit/Build/BuildReuse.swift`), salted by `BuildService.digestSalt`, which already includes `frontendArgs + linkArgs` (`BuildService.swift:207,347`). Any new flag invalidates the cache automatically. The package cache key also folds in `env.triple` and `env.sdkVersion` (`PackageBuildPlan.swift:224`).
- **The system prompt is frozen per thread.** `AgentPrefix` (`Agent/AgentPrefix.swift`) is stored with each thread and replayed, because thinking signatures bind to it. It's built at `Sources/Agent/AgentChatSession.swift:225`.

Tests use Swift Testing in `host/EditRunKit/Tests/EditRunKitTests/`. There is no test target for the host app, so testable logic goes in EditRunKit and `host/Sources` only does wiring.

Suite command: `cd host/EditRunKit && swift test --filter <Suite>`. The full suite runs under `heavy` at the end.

---

## Step 1: `BuildSettings` model, decoding and validation
**Files:** new `EditRunKit/Sources/EditRunKit/BuildSettings.swift`; `Project.swift`.
- `public struct BuildSettings: Codable, Equatable, Sendable`, fields below. Each key is decoded with `decodeIfPresent ?? default`.

  | Field | Type | Default |
  |---|---|---|
  | `swiftMode` | `enum SwiftLanguageMode: Int` (5, 6) | 5 |
  | `strictConcurrency` | `enum StrictConcurrency: String` (minimal, targeted, complete) | minimal |
  | `optimization` | `enum Optimization: String` (debug, release) | debug |
  | `customFlags` | `[String]` | `[]` |

- `var effectiveConcurrency`: `.complete` when `swiftMode == .six`, otherwise the stored value. The stored value is kept, so switching back to 5 restores it.
- `static func isValidFlagName(_:) -> Bool`: matches `^[A-Za-z_][A-Za-z0-9_]*$` and is ASCII only.
- Immutable update shared by the UI and the tool: `func setting(_ key: Key, to value: String) throws(BuildSettingError) -> BuildSettings`.
  - `Key` is `swift_version`, `strict_concurrency`, `optimization` or `custom_flags`.
  - `custom_flags` takes space- or comma-separated names; an empty string clears them. Names are de-duplicated in order. Bad names throw an error that names the offender. Cap: 32 flags of up to 64 characters each.
- `Project` gains `public var build: BuildSettings`: `init` defaults it to `.default`, `decodeIfPresent(.build) ?? .default`, and it's added to `CodingKeys`.

**Failing tests first:** `BuildSettingsTests.swift`.
- An old manifest with no `build` key decodes to defaults. Use a literal JSON fixture copied from a current `project.json`.
- A partial `build` object fills in the missing keys.
- Encode then decode round-trips.
- Flag names accepted: `DEBUG_MENU`, `_X`. Rejected: `1X`, `A-B`, `-DX`, `A B`, `É`, empty.
- Mode 6 forces effective concurrency to complete, and returning to mode 5 restores the stored value.
- `setting(_:to:)`: each key changes only that key; bad values (`swift_version` "7", `optimization` "fast") throw; flags are de-duplicated; the cap is enforced.

**Verify:** `swift test --filter BuildSettingsTests`

## Step 2: build arguments for each setting (app module only)
**Files:** `BuildArgs.swift` (`frontend`, lines 55–71).
- Add a `settings: BuildSettings = .default` parameter.
  - `-Onone` or `-O`; `-swift-version 5|6`.
  - `-strict-concurrency=targeted|complete` only when `effectiveConcurrency != .minimal`.
  - `-D NAME` for each flag.
- With defaults the output must match today's exactly, so existing projects stay unchanged.
- `BuildArgs.module` (packages) doesn't change: dependencies keep their manifest settings.

**Failing tests first:** extend `BuildArgsTests.swift`.
- Default settings give exactly today's argument array (keep a golden copy).
- Each non-default setting adds or swaps the expected flags.
- Mode 6 emits `-strict-concurrency=complete`.
- `-D` flags appear in order.
- Each non-default setting gives a different array from the default. This is the cache invalidation test, because the digest salts on the args.
- `module(...)` output is unchanged whatever settings the project has.

**Verify:** `swift test --filter BuildArgsTests`

## Step 3: minimum-iOS resolver
**Files:** `Agent/GuestTarget.swift`. Replace `static let minOS` with a pure resolver:
- `public static func minimumOS(deviceOS: OperatingSystemVersion, sdkVersion: String?) -> String`.
- Returns `major.minor` of min(device, SDK).
- The SDK version is parsed numerically, so 27.10 > 27.9. An unparsable or nil SDK version (such as `"bundled"`) falls back to the device version.
- `public struct ResolvedTarget { minOS, sdkVersion, source: .thisDevice | .simulator | .sdk }` carries both values and the UI label.

**SDK version source:** `SDKLocator.Status.installed(_, version:)` for the downloaded device SDK. For the bundled simulator SDK, read `Version` from the SDK's `SDKSettings.json` through a new `SDKLocator.sdkVersion(at:)`. Test it with a temp-dir fixture.

The phone's version is passed in (`ProcessInfo.processInfo.operatingSystemVersion` at the call site), never read inside EditRunKit. On the simulator that value is the runtime's version, which is what the spec asks for.

**Failing tests first:** `GuestTargetTests.swift`.
- Phone newer than the SDK resolves to the SDK version.
- Phone older resolves to the phone version.
- Equal versions resolve to that version.
- Simulator runtime 27.2 with a bundled SDK resolves to 27.2.
- Patch versions are dropped (27.2.1 → 27.2).
- An SDK of "bundled" falls back.
- 27.10 is greater than 27.9.
- `SDKSettings.json` is read, and a missing or corrupt one gives nil.

**Verify:** `swift test --filter GuestTargetTests`

## Step 4: one resolver for all four uses; remove both 17.0 copies
**Files:**
- `host/Sources/BuildService.swift`: `buildEnvironment` at :373 resolves per build; `frontend` at :199 gets `project.build`.
- `host/Sources/Runner.swift`: delete `RunConfig.minOS` and `sdkVersion` (:22–23); `triple` (:25) and link args (:162) take a `ResolvedTarget`.
- `host/Sources/GuestPackager.swift`: `GuestSpec` gains `minOS`, and :83 uses it.
- Every `*E2E.swift` that touches `RunConfig.minOS`.
- `ToolchainLayout.environment` keeps its signature.

There's no host test target, so the testable logic is in Steps 2–3. Update the tests that hard-code `17.0`: `BuildArgsTests`, `PackageBuildPlanTests`, `PackageBuildRunnerTests`, `BuildEnvTests`, `ExportPlistTests`, `AgentPromptTests:136`. Make them use a fixed injected version, not the literal.

**Verify:**
- `rg -n '"17\.0"|RunConfig\.(minOS|sdkVersion)' host/Sources host/EditRunKit/Sources` returns nothing. The only expected `17.0` left is `host/project.yml:5`, the host app's own deployment target.
- The sim build from Step 10 compiles.

## Step 5: storing settings
**Files:** `ProjectStore.swift`. Add `@discardableResult func setBuildSettings(_ id: UUID, _ settings: BuildSettings) throws -> Project`, following `setIcon` (:130): load, replace, `saveManifest`, `didChangeProjects()`.

**Failing tests first:** `ProjectStoreTests`.
- Settings persist across `load`.
- An existing manifest without `build` loads, and is rewritten only when a setting changes.
- Other fields are preserved.

**Verify:** `swift test --filter ProjectStoreTests`

## Step 6: agent prompt
**Files:** `Agent/AgentPrompt.swift` (:16, :25, :63), `Agent/AgentPrefix.swift` (`current(...)`), `Sources/Agent/AgentChatSession.swift:225`.
- `AgentPrompt.system(webSearch:build:)` with `struct BuildContext { minOS, settings }`.
- Line 25 becomes: "The deployment target is iOS <minOS> (this iPhone). APIs up to that version need no `#available`."
- Add one line listing the Swift mode, concurrency, optimization and flags.
- Add a line telling the agent to use `set_build_setting` when a build error is caused by a setting, and to tell the user what it changed.

**Failing tests first:** `AgentPromptTests`.
- The prompt contains the injected min OS and each non-default setting.
- Defaults still render the prompt.
- No `17.0` literal remains.

**Verify:** `swift test --filter AgentPrompt`

## Step 7: `set_build_setting` tool
**Files:** `Agent/AgentTools.swift`:
- name constant `setBuildSettingName`;
- definition: `key` enum of the four keys, `value` string;
- `ToolCall.setBuildSetting(BuildSettings.Key, String)`;
- `ToolValidator.validate` case, which runs `BuildSettings.setting` against the defaults to reject a bad value early.

Executor: `Agent/ProjectToolExecutor.swift`, next to `.renameApp` (:132). It loads the project, applies the setting, saves through Step 5, and returns text like "Set Swift language mode to 6. The next build uses it." Errors carry the validation message.

Setting `strict_concurrency` while in mode 6 returns `isError` with "Swift 6 mode always uses Complete". This matches the disabled picker in the UI.

**Non-strict:** 12 of the 20 strict slots are taken, so there is room. I still recommend leaving it out of `strictToolPriority`: the input is two plain strings validated on our side, and keeping it non-strict avoids spending `StrictSchemaBudget`.

**Failing tests first:**
- New `SetBuildSettingToolTests.swift`: each key valid; unknown key; bad value; bad flag name; concurrency in mode 6; a no-op returns "already".
- The persisted value is visible in `ProjectStore.load`.
- `ToolValidatorTests:118` tool list.
- Any eval or spec snapshot of tool names.

**Verify:** `swift test --filter "SetBuildSetting|ToolValidator|AgentTools"`

## Step 8: Build Settings screen (UI styling, TDD-exempt)
**Files:**
- New `host/Sources/UI/Project/BuildSettingsView.swift`.
- `host/Sources/UI/ProjectView.swift` (⋯ menu at :221–249): add "Build Settings" next to "Build Status", presented as a `.sheet` like its neighbours.

The view is a grouped `Form` in a `NavigationStack` with a Done button. It uses `SettingsRow`/`LabeledContent` and `settingsAccessibilityLayout()` (`UI/Settings/SettingsRow.swift`). `SigningRuntimeView.swift:69–157` is the footer pattern.

The view takes `ProjectStore` and the project ID by injection. It writes every change through `BuildSettings.setting` and then `setBuildSettings`.

| Section | Content | Footer |
|---|---|---|
| Minimum iOS | Read-only "27.2 (this iPhone)", or "(Simulator)" | "Your app can use any API up to this version without an availability check." |
| Swift language mode | Picker 5 / 6 | "Swift 6 turns data-race warnings into errors." |
| Strict concurrency | Picker; shows "Complete" and is disabled at mode 6 | "How strictly the compiler checks code that runs at the same time." |
| Optimization | Picker Debug / Release | "Release runs faster but builds slower and is harder to debug." |
| Custom flags | Rows with swipe-to-delete, plus an add field that shows the validation error inline | "Names you can test with `#if`, like `SHOW_DEBUG_MENU`." |

**Demo and screenshots:**
- Add a demo scene following the `-ui-demo` / `-settings-demo` pattern (`UI/Settings/SettingsDemo.swift`): `build-settings` (defaults) and `build-settings-swift6` (mode 6 with two flags and one invalid draft).
- New `scripts/sim-build-settings-screens.sh`, copied from `sim-settings-screens.sh`. It writes `work/dist/screens/build-settings-<scene>-{light,dark,ax5}.png`.

**Verify:**
- Run the script.
- Inspect every PNG against the HIG before posting it (see memory "Inspect screenshots before posting"): truncation at AX5, disabled-picker contrast in dark mode, footers wrapping.

## Step 9: fresh-context review
Dispatch `review` on `git diff main...HEAD`. Severity bar: P0/P1, plus anything a real project can hit: stale cache, rejected valid flag, accepted invalid input, mismatched min OS between triple/link/plist.

## Step 10: integration gate
1. Check `uptime` (≤ ~30), then `cd host/EditRunKit && heavy swift test`, in the background.
2. Run the sim build:
   ```
   (cd host && xcodegen generate) && (cd host && heavy xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination "id=$(cat ../work/sim-udid)" -derivedDataPath "$DD" build)
   ```
   Pattern from `scripts/sim-package-build.sh:20–23`. Install, then run `scripts/sim-build-settings-screens.sh` for light, dark and AX5.
3. Sim smoke test: `scripts/sim-run.sh` or `sim-e2e.sh` builds a template project with defaults, the build log shows `arm64-apple-ios<runtime>-simulator`, and it runs.
4. Clean up: shut down only the UDIDs you booted, and remove `$DD`.
5. Append to `work/dist/s15-retest.md`:
   - [ ] Build Settings: ⋯ → Build Settings opens; Minimum iOS reads "<phone iOS> (this iPhone)".
   - [ ] An app calling an iOS 18+ API with no `#available` (e.g. `MeshGradient`) builds and runs on the phone.
   - [ ] An existing project made before this update builds unchanged with the defaults shown.
   - [ ] Swift 6: concurrency shows Complete and is disabled; a concurrency error fails the build; the agent fixes it or calls `set_build_setting` and says so in the chat.
   - [ ] Release (`-O`) builds and runs, and the next build after switching recompiles (no reuse).
   - [ ] A custom flag `SHOW_X` enables an `#if SHOW_X` branch; `1BAD` is rejected inline.
   - [ ] A project with a package still builds after changing settings, and the package keeps its own settings.

---

## Risks and open questions
1. **Stale prompt (spec gap).** The settings and min OS in the system prompt are frozen with each thread's `AgentPrefix`. When the agent changes a setting, the tool result reports the new value. When the user changes one in the UI mid-thread, the agent isn't told. **Recommendation:** add a one-line "Build settings changed: …" note to the next user turn when the thread's snapshot differs. Needs Evan's call, since it's outside the spec.
2. **Exported and shared IPAs.** The guest's `MinimumOSVersion` becomes this phone's iOS, so an Export to store or AltStore copy won't install on older devices. This follows from the spec, but it should be stated in the export UI or deferred as a follow-up.
3. **Package cache.** It keys on the triple, so every iOS update recompiles packages once. This is correct but costs a cold build.
4. **`-O` on device.** It raises the compiler's memory use and build time; watch for jetsam on large projects. The device check covers it.
5. **Frontend flag spelling.** `-strict-concurrency=` and `-swift-version 6` haven't been verified against the vendored frontend (swiftlang-6.4.2). Unit tests only check the args; the sim build in Step 10.3 should include one mode-6 build.
6. **Simulator SDK version.** If the downloaded device SDK lacks `SDKSettings.json`, the manifest version still covers it. If the bundled simulator SDK lacks it too, the min OS falls back to the runtime version and `-platform_version` needs a fallback value: use the runtime version and log it.
7. **Tool lists in evals.** Eval fixtures (s35) may pin tool lists or prompt text; adding the tool may need fixture updates.
8. **Suggested dispatch split:** Steps 1–5 as one `implement` at medium effort; Steps 6–7 as `implement` at medium; Step 8 as `implement` at medium, since it follows existing patterns and makes no new design calls. Then Steps 9 and 10.

I ran two explore dispatches for discovery (UI and scripts, engine); both have finished and nothing is still running.

## Resolved (orchestrator)
1. Stale prompt: yes — when a thread's build-settings snapshot differs from the project's current settings, prepend a one-line "Build settings changed: …" note to the next user turn (no change to the frozen AgentPrefix). Test it in EditRunKit.
2. Exported IPAs: keep the resolved min OS (spec). Do not change export; flagged to Evan as a follow-up.
5. Step 10.3 must include one Swift-6 + strict-concurrency build and one Release build on the sim to verify the frontend flag spellings.
6. Fallback as proposed (runtime version, logged).
8. Single implement dispatch runs steps 1–8 + 10 in order; orchestrator runs step 9 review.
