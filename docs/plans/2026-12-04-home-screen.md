# Apps home screen implementation plan (2026-12-04)

Spec: `docs/specs/2026-12-04-home-screen.md`. If this plan and the spec disagree, the spec wins. Save this plan as `docs/plans/2026-12-04-home-screen.md`.

## Findings that shape the plan
- **Last-launched time is not stored anywhere today.** `GuestLauncher` only keeps `runningProjectID`, `lastExit` and `lastReport`, all in memory. The installed bundle's modification time is no use either: every Build & Run reinstalls it, and a launch from the home screen won't touch it. Plan: a `last-launch.json` per project, next to `last-build.json`.
- **The agent tool reaches the project through `ProjectToolExecutor(store:projectID:builder:)`.** It is built in `AgentChat.swift:121` and `EvalRunner.swift:80`. So `set_app_icon` can write through `store.setIcon(projectID, …)`. The symbol check has to be injected through `AgentChat` and `EvalRunner`.
- **The host has no unit-test target** (`project.yml` has only the app, a framework, a library and an extension). `GuestLauncher` is host glue. So the spec's "launchInstalled preflight = Build & Run" check is split in two:
  - the outcome mapping moves into EditRunKit and is unit-tested;
  - the shared code path is proven in a simulator scenario with a configurable stub.
  This departs from the letter of the spec.
- **Lab and spike guests also install into `Documents/Applications`**, as `studio.blackpaw.guest.<sample>[.b<N>]`. The orphan sweep must only consider IDs that match the project pattern `^studio\.blackpaw\.guest\.p[0-9a-f]{8}$` (`ProjectStore.bundlePrefix` plus 8 hex characters).
- **The e2e scenarios set `path = [.project(id)]` inside the NavigationStack.** If Apps becomes the default tab, that project screen ends up on a hidden tab and `sim-e2e`, `sim-agent-e2e` and `sim-agent-chat-e2e` break. The root has to choose the Projects tab whenever a scenario is active.

## Chunk A: icon model and launch history (EditRunKit only)
**A1. `AppTint` and `AppIcon`**: new file `EditRunKit/AppIcon.swift`.
- `AppTint: String, Codable, CaseIterable`, 12 cases: red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown.
- `AppIcon { symbol: String; tint: AppTint }`.
- `static func derived(from name:)` returns symbol `app.fill` and a tint picked by FNV-1a 64 over `name` as UTF-8, mod 12. Never use `hashValue`, which is seeded per process.
- Failing tests (`AppIconTests`):
  - The same name gives the same tint across calls.
  - A pinned vector, `"Weather"` → a fixed tint, guards against the hash changing.
  - A tint string outside the palette fails to decode.

**A2. `Project.icon` with backward-compatible decoding.** Touches `Project.swift`, `ProjectStore.swift`.
- `var icon: AppIcon`. A custom `init(from:)` uses `decodeIfPresent` and falls back to `.derived(from: name)`.
- The memberwise init gains `icon: AppIcon? = nil`.
- `create` stores the derived icon.
- New `ProjectStore.setIcon(_ id:, _ icon:) throws -> Project`, which loads, sets and saves like `rename`.
- Failing tests (`ProjectStoreTests`):
  - A legacy `project.json` with no `icon` key loads with the derived icon.
  - After `setIcon`, `rename` and `addFile`, the icon is still there.
  - `create` writes an icon.
- Note: a legacy project that is renamed before anything saves its manifest gets a tint from the new name. That's acceptable because the spec derives from the name.

**A3. Last-launch sidecar.** `ProjectStore.lastLaunch(_:) -> Date?` and `saveLastLaunch(_:at:)`, stored as `last-launch.json` with ISO 8601 dates.
- Failing test: a round trip works, and a missing file reads as nil.

**A4. `AppSymbolCatalog`.**
- `curated: [String]`, about 150 names, includes `app.fill`.
- `search(_ query:)` matches substrings case-insensitively, treating `.` as a space.
- Tests:
  - No duplicates.
  - The search behaves as described.
  - Under `#if canImport(AppKit)`, every curated name resolves with `NSImage(systemSymbolName:)`. This is a macOS stand-in for iOS, so A4 also adds a DEBUG log in the host that counts unknown names when the sheet loads.

**Verify:** `cd host/EditRunKit && swift test --filter 'AppIcon|ProjectStore|AppSymbolCatalog'`

## Chunk B: installed bundles, removal, sweep, listing (EditRunKit)
**B1. `GuestInstaller.installed(bundleId:) throws -> InstalledApp`.**
- `InstalledApp` holds `guest: InstalledGuest`, `executable`, `buildNumber: Int?` (from `CFBundleVersion`) and `installedAt` (the `LCAppInfo.plist` modification time).
- It rebuilds `InstalledGuest` from `LCAppInfo.plist`, reusing the `existingDataUUID` logic.
- It throws `.notInstalled` or `.invalidBundleId`.
- New `installedBundleIDs() -> [String]` lists `*.app` folders, skipping dot-prefixed staging folders and symlinks.
- Failing tests:
  - Install, then `installed` returns the same data UUID and build number.
  - A missing bundle or a missing `LCAppInfo` throws.
  - A staging folder is not listed.

**B2. `GuestInstaller.uninstall(bundleId:) throws -> UninstallReport`.** Safety rules, each with its own failing test:
- (a) `isSafeBundleId`. The app URL must resolve, after `resolvingSymlinksInPath`, to a direct child of the resolved `applicationsURL`. Refuse if the `.app` itself is a symlink.
- (b) Data containers come only from `LCDataUUID` plus each `LCContainers[].folderName` in that bundle's `LCAppInfo`. Each must parse as a `UUID`. Each target must resolve to a direct child of `Data/Application` and must not be a symlink.
- (c) Skip any UUID that another installed bundle's `LCAppInfo` references, and report it.
- (d) Remove the app first, then the data. A partial failure then leaves only a harmless orphan container.
- (e) Never touch `Tweaks/`, the `Data/Application` root or anything outside `root`.

Tests:
- Uninstall removes the bundle and its container.
- A sibling app and its data survive.
- An `LCAppInfo` naming `../x`, an absolute path, or a UUID shared with another app removes nothing outside the allowed set.
- A symlinked `.app` is refused.

**B3. `OrphanSweep.run(installer:, projects:, skippedManifests:) -> SweepReport`.**
- Candidates must match the project bundle pattern and have a bundle ID that is in no project.
- It does nothing at all if `skippedManifests` is non-empty: a corrupt manifest must never make a real app look like an orphan.
- Each candidate goes through `uninstall`.

Failing tests:
- Only unmatched `p<hex8>` bundles are removed.
- Lab IDs (`…guest.hello`, `…guest.hello.b3`) survive.
- Nothing is removed when manifests were skipped.
- The report counts are correct.

**B4. `InstalledAppsCatalog.list(projects:, installed: [String: InstalledApp], lastLaunch: (UUID) -> Date?) -> [HomeApp]`**, a pure function.
- It joins projects with installed apps by bundle ID and drops uninstalled projects.
- Order: `lastLaunch` descending, then `installedAt` descending, then name.

Failing tests: the three spec cases, plus the fallback for apps installed before this change, which have no `last-launch.json`.

**B5. `GuestLaunchRecord.source`.**
- `enum Source: String { case build, home }`. It is decoded with `decodeIfPresent ?? .build`.
- Add `tapToFirstSceneMs: Double?` so the device timing has its own field rather than reusing `editToRunMs`.
- Failing tests: an old record decodes as `.build`, and a home record encodes `"source":"home"`.

**B6. Extract the sign verdict.** Move "sign error → outcome, `signatureValid` false → `.signatureRejected`" out of `GuestLauncher:155-160` into `GuestLaunchRecord.Outcome?(signError:signatureValid:)`.
- Table test for nil, the two LC certificate keys, another error, and an invalid signature.

**Verify:** `swift test --filter 'GuestInstaller|OrphanSweep|InstalledAppsCatalog|GuestLaunchRecord'`

## Chunk C: launcher (host glue)
**C1. `GuestLauncher` refactor.**
- Split `launch(guest:…)` into a shared `run(launchID:, source:, resolve: () throws -> (InstalledGuest, build: Int), …)`. The order stays: generation bump → wait for the previous guest → preflight → resolve → sign (`force = !signedBundles.contains`) → sign verdict (B6) → launch.
- `launch(guest:)` resolves by calling `GuestInstaller.install`.
- New `launchInstalled(bundleId:projectID:requestedAt:)` resolves by calling `installed(bundleId:)`. A missing bundle gives `.launchFailed` with the detail "This app isn't installed. Build it from Projects."
- The run directory for a home launch is `runs/<stamp>-<executable>-home`. Its `result.json` holds only `launch`, with no build section.

**C2. Launch history.**
- Add `@ObservationIgnored var onLaunched: (@MainActor (UUID) -> Void)?`, called from `recordLaunched` for both sources.
- The root wires it to `store.saveLastLaunch`, the same way `rebuild` is wired now.

**C3. `removeInstalled(bundleId:projectID:) async throws -> UninstallReport`.**
- If this project is running, call `stop()` and wait for the exit to be confirmed, reusing `TerminationWait` and the existing timeouts.
- Refuse while a launch for that project is still preparing.
- Then call `GuestInstaller.uninstall`.

**C4. `StubGuestRuntime` becomes configurable.** Add an init with `requiresCertificate`, `extensionBundleId` and `signOutcome`; the defaults keep today's behaviour.

**Verify:**
- `cd host && xcodegen generate`
- `heavy scripts/build-host.sh`, started in the background
- Regression run: `heavy scripts/sim-e2e.sh`

## Chunk D: UI (host)
**D1. Root `TabView`.**
- New `AppRootView`: `TabView(selection:)` with **Apps** (default) and **Projects**.
- `EditorRootView`'s NavigationStack becomes the Projects tab, unchanged.
- `.guestPresentation`, the Lab cover, the runs share sheet and the export alert move to the `TabView`.
- Initial tab: `scenario?.initialTab ?? (scenario == nil ? .apps : .projects)`. Existing e2e and `-ui-demo` launch arguments keep landing on Projects.
- `App.swift:18` is unchanged except that it now creates `AppRootView`.
- "Open project" from Apps switches to the Projects tab and sets `path = [.project(id)]`.

**D2. `AppsHomeView` and `AppsHomeModel`** (`@Observable`, host side).
- Reloads on appear, on `launcher.lastReport`, on `session.lastBuildRevision` and after a delete.
- `LazyVGrid` of `AppIconView` tiles: a rounded square with the symbol on the tint, the name below, and a running dot when `runningProjectID` matches.
- Tap: `launcher.show()` if this app is running, otherwise `launchInstalled`.
- Context menu: Open project, Edit icon, Stop (only while running), Delete app. Delete app asks for confirmation, then calls `removeInstalled`.
- Empty state: `ContentUnavailableView` with a button that switches to Projects.
- A failed launch uses the existing Import certificate action wherever Build & Run uses it. Follow how `ProjectView` turns `lastReport` into a notice, and reuse it rather than writing a second version.

**D3. `AppTint+Color.swift` and `AppIconView`.**
- Map each tint to a system colour, which adapts to light and dark.
- Per-tint glyph colour: white, except dark on yellow, mint and cyan.

**D4. `EditIconSheet`.**
- `.searchable` over `AppSymbolCatalog`.
- A 12-swatch palette.
- A live `AppIconView` preview.
- Save calls `store.setIcon`.

**D5. Project delete.**
- `ProjectListView.delete` awaits `removeInstalled`, then `store.delete`. If the uninstall fails, the project is kept and the error is shown.
- New confirmation copy: "Its files, installed app and app data will be removed. This can't be undone."

**D6. Startup sweep.**
- Runs once, in the root's `.task`, behind the UserDefaults flag `appsHome.orphanSweep.v1`, which is set only after the sweep succeeds.
- Skipped in `-ui-demo`.
- Writes `runs/<stamp>-orphan-sweep/result.json` with the counts, so Share All Runs carries them into `docs/history/RESULTS.md`.

**D7. UI demo scenes and screenshots.**
- `-ui-demo apps-grid` (5 seeded installed apps, one shown as running), `apps-empty` and `edit-icon`.
- New `scripts/sim-home-screens.sh`, modelled on `sim-stage6-screens.sh`, captures light and dark.

**Verify:** `heavy scripts/build-host.sh`, then `heavy scripts/sim-home-screens.sh`. Post the PNGs.

## Chunk E: simulator e2e
**E1. `-home-e2e` scenario** (new `HomeE2E.swift`, modelled on `E2E.swift`), driving the real models with the stub runtime:
1. Build projects A and B.
2. Launch A with `launchInstalled`, then B. Check that B's record is `launched` with source `home`, A's is `replaced`, and `stub.liveGuestNumbers` has exactly one entry.
3. Check that the catalog order is B, then A.
4. Call `removeInstalled(B)`. Check that B's tile is gone and that its `Data/Application` UUID folder no longer exists.
5. Delete project A. Check that its bundle and data are gone.
6. Parity: with a stub that requires a certificate and has none, `launch` and `launchInstalled` both give `certificateMissing`. With `extensionBundleId` nil, both give `extensionMissing`. With `signOutcome.signatureValid` false, both give `signatureRejected`.
7. Write `Documents/home-e2e/home-e2e.json` and screenshot markers.

**E2.** `scripts/sim-home-e2e.sh` (copy of `sim-e2e.sh`) plus a verdict.
- The verdict logic goes in EditRunKit as `HomeE2EVerdict`, with a test, like `E2EVerdict`.

**Verify:** `swift test --filter HomeE2EVerdict`, then `heavy scripts/sim-home-e2e.sh` in the background.

## Chunk F, last: `set_app_icon` agent tool
This chunk overlaps with agent-questions; see Risks.
- **F1. Tool definition** in `AgentTools.swift`:
  - `ToolCall.setAppIcon(symbol:tint:)`.
  - Add a `set_app_icon` row to `definitions`. Its parameters are strings, so it fits the existing table.
  - In `ToolValidator`, check the tint against `AppTint.allCases`; the error message lists all 12.
  - Failing tests (`ToolValidatorTests`): a good input, a bad tint, a missing key.
- **F2. Executor**:
  - `ProjectToolExecutor` gains a required `isKnownSymbol: @Sendable (String) -> Bool`.
  - `.setAppIcon` checks the symbol, then calls `store.setIcon`, and returns `Effect.setIcon(AppIcon)`.
  - An unknown symbol becomes an `isError` result.
  - Pass the check through `AgentChat` and `EvalRunner`. The host's `AgentKit` supplies `UIImage(systemName:) != nil`.
  - Failing tests (`ProjectToolExecutorTests`): a good symbol persists to `project.json`; an unknown symbol is an error and `project.json` is unchanged.
- **F3. System prompt.** `AgentPrompt.system` gains one line under Tools and one under Workflow: "When creating a new app, call set_app_icon once."
- **F4. Scripted coverage.** Add a `set_app_icon` step to the scripted backend run in `AgentChatE2E`, and assert the icon in that verdict. No live API calls.

**Verify:** `swift test --filter 'ToolValidator|ProjectToolExecutor|AgentChat'`, then `heavy scripts/sim-agent-chat-e2e.sh`.

## Chunk G: integration gate
- Run `swift test` in full.
- Regenerate the project with `xcodegen generate`.
- Run all four simulator scripts under `heavy` in the background: `sim-e2e`, `sim-agent-e2e`, `sim-agent-chat-e2e`, `sim-home-e2e`. Then the screenshot script.
- Hand off to Evan for the device checklist in the spec.
- Add a `docs/history/RESULTS.md` section with tap → first-scene time (`tapToFirstSceneMs`), the verdict and the sweep counts.

## Review gates
- **A, D, E, F:** `review`.
- **B and C:** `review.concurrency`, because they delete user data and change launcher state. The bar for B2/B3 is any path that could delete outside `Applications/<id>.app` or `Data/Application/<uuid>`: that counts as P0.
- One round each, and a re-review only if that round finds a P0 or P1.

## Order and parallelism
- A and B can run in parallel (separate files, except that both touch `ProjectStore.swift`; A owns it).
- C depends on B. D depends on A and C. E depends on D. F depends on A only, but lands last.

## Risks and open questions
1. **Overlap with agent-questions.** Both features touch `AgentTools.swift` (the `ToolCall` enum, `definitions`, the validator switch), `AgentPrompt.swift` and probably `AgentChat.swift`, where `ask_user` adds a handler and `set_app_icon` adds the symbol check. `ask_user` has non-string parameters, so it will probably rework the "all parameters are strings" table. Chunk F should be rebased on top of it and keep its edits to additive single rows. F does not touch `AgentRunner.swift`.
2. **Prompt change.** The new `AgentPrompt` line invalidates the prompt cache and makes eval runs before and after it less comparable. Note it in the eval record.
3. **First tap after the host relaunches force-signs.** `signedBundles` is empty after a relaunch, so the first tap re-signs the app, which adds sign time to tap → first scene. That keeps preflight the same as Build & Run. Measure it on device before considering trusting `LCPatchRevision`.
4. **Long-press menu screenshot.** `simctl` can't long-press. Before D7, check whether `idb` or `axe` is on Dionysus. If neither is, the menu screenshot comes from Evan's device run. A DEBUG scene that fakes the menu would not be the real thing.
5. **Contrast.** Yellow, mint and cyan with a white glyph are hard to read. D3 uses per-tint glyph colours; check them in the light and dark screenshots.
6. **Runs tooling.** A home run directory's `result.json` has no `build` key. An explore pass should confirm that `BuildStatusView`, `RunsExporter` and the verdict scripts tolerate that, or the fix goes into C1.
7. **The stale tile.** If a project is deleted while its build is compiling, the build's launch reinstalls the app as an orphan. Accept it: the next sweep only runs if the flag is reset. Record it as an accepted risk, or make `removeInstalled` cancel the pending launch in the ledger. **Decision for the orchestrator:** recommend accepting it.
8. **The sweep is one-time.** Later orphans can only come from crashes between the uninstall and `store.delete`. Because the uninstall runs first, that would leave an app-less project, not an orphan.

## Orchestrator resolutions (2026-12-04)
1. Host has no unit-test target: the split (outcome mapping unit-tested in EditRunKit, shared path proven in `-home-e2e` parity step) is accepted as the spec's launchInstalled-preflight check.
2. Risk 7 (project deleted mid-build reinstalls an orphan): accepted risk.
3. Risk 3 (first tap after host relaunch force-signs): accepted; measure on device.
4. Risk 4: long-press menu screenshot comes from Evan's device run if no idb/axe; no faked menu scene.
5. Risk 6: the implementer confirms BuildStatusView/RunsExporter/verdict scripts tolerate a result.json without `build` while doing C1, fixing there if not.
6. Implementation runs in its own worktree/branch `home-screen`. Chunk F is done only after `agent-questions` merges to main: rebase onto it first.

## Accepted risks, Chunks A and B (review of 6344789..0c92788, 2026-12-04)
No P0 or P1 findings. Recorded and not fixed:
1. **Time-of-check gap before `removeItem`.** `uninstall` validates each path (not a symlink, direct child of its parent) and then deletes it a few lines later. Something that swaps a validated folder for a symlink in that window would be followed. Only the app itself writes to `Documents/Applications` and `Data/Application`, and nothing runs concurrently with an uninstall (C3 stops the guest first), so no realistic workload reaches it.
2. **An unreadable `LCAppInfo.plist` on another installed app counts as referencing no containers.** The shared-container check can then miss a container that app really uses. LiveContainer writes these files itself and a corrupt one would already stop that app launching.
3. **A project folder with no readable manifest blocks the sweep.** `OrphanSweep` refuses to run while `ProjectStore.list()` has any skipped directory or a read error. That is the safe direction: the cost is orphans surviving until the folder is fixed.
4. **`GuestLaunchRecord` has a hand-written `init(from:)`.** It exists to default `source` for old records. Adding a stored property means updating the decoder too, or the new field never decodes. `GuestLaunchRecordTests` round-trips a fully populated record, which catches a missing field.

## Deviations
1. **Host build command (Chunks C, D, E, G).** The plan says `heavy scripts/build-host.sh`. That script builds the LLVM/clang/swift-frontend toolchain from source (`work/src/swift`, hours of CPU) and never touches the app, so it cannot verify host code. The spec's intent is a host build and an e2e run, so the app is built with the command from `docs/plans/2026-12-02-edit-run-loop.md`: `heavy xcodebuild -project host/OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination id=<udid> -configuration Debug -derivedDataPath work/build/dd build`, after `xcodegen generate`.
2. **Isolated simulator environment.** A worktree has no `work/` (gitignored) and `sim-e2e.sh` installs onto the one simulator in `work/sim-udid`, which the parallel `agent-questions` branch also uses. This worktree therefore has its own `work/`: symlinks to the shared read-only toolchain artifacts in the main checkout's `work/dist`, its own DerivedData, `sim-runs`, `screens` and `sim-udid`, and a dedicated simulator (`ondevice-swift-home-screen`, iPhone 17 Pro, iOS 27.2). `vendor/LiveContainer/Dependencies` is a symlink excluded through the worktree's `info/exclude` (the `.gitignore` entry only matches directories).
3. **UI demo roots (Chunk D).** The orchestrator asked that the demo's project root and install root stay paired, so a normal sweep never removes seeded apps. The demo store was already `Documents/UIDemo/Projects`, so the paired install root is `Documents/UIDemo` (`UIDemo.installRoot`), not the literal `Documents/Applications`. `App.installRoot(for:)` hands that root to the launcher in `-ui-demo` runs and `EditorEnvironment.installRoot` to the Apps tab and the sweep; the sweep never runs for scripted scenarios or the demo (`AppRootView` runs it only when `env.scenario == nil`). The real `Documents/Applications` is untouched by the demo.
4. **No long-press menu screenshot (Chunk D, resolution 4).** `idb` and `idb_companion` are installed, but `idb ui tap` needs `SimulatorKit.framework`, which Xcode 27.2 no longer ships (`SimulatorKit is required for HID interactions`); `axe` is not installed. The shot is skipped, with no stand-in scene. It has to come from the device run.

## Accepted risks, Chunk C (review of 0c92788..HEAD, 2026-12-04)
No Build & Run regression. P1 (launch vs removal of one project) and two P2s are fixed (`ProjectLaunchClaims`, run directory created up front, sweep skips when `Projects/` is absent). Recorded and not fixed:
1. **The run-folder stamp has 1 s granularity.** `runs/<stamp>-<executable>-home` collides if two launches of one app start in the same second (the second launch replaces the first, so this takes a double tap). The two runs then share `log.txt` and `result.json`, the later record winning. Evidence is blurred, nothing is lost or deleted.
2. **`.replacing(old: P, next: nil)` after a failed SIGKILL.** If a guest ignores SIGKILL for the whole kill window, the session stays in `.replacing` and `removeInstalled` throws `didNotExit` until the process finally goes. The user sees "The app didn't exit. Try again in a moment." and the app is left installed; nothing is half-deleted.
3. **A false "This app is starting" refusal.** `removeInstalled` refuses while any launch request for the project is registered, including one that was about to fail on the removal claim. A retry a moment later succeeds.

## Accepted risks, Chunks D and E (review of the D/E range, 2026-12-04)
No P0 or P1 findings. Recorded and not fixed:
1. **White glyphs on green, orange and teal tints are below 3:1 contrast.** Only the light tints (yellow, mint, cyan) get a dark glyph. White on the saturated system green, orange and teal is the same choice iOS makes for its own icons, and the tile also carries the app name beneath it.

## Accepted risks, Chunk F (review, 2026-12-04)
No P0 or P1 findings. Recorded and not fixed:
1. **Project delete checks "agent is running" before the exit wait.** `ProjectListView.delete` refuses while the agent works on the project, then awaits `removeInstalled`, which can wait for a guest to exit. An agent request that starts during that wait is cancelled by `agentChats.discard()` once the project is deleted, and no writes reach the deleted folder.
2. **Undo does not restore an icon the agent set.** Undo puts back the files and `fileOrder` from the request's snapshot; the icon lives in `project.json` beside them and is not part of the snapshot, so an undone request keeps the icon it chose. The user can change it from the Apps tab.
