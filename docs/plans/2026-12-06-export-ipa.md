# Plan: Export to SideStore (spec docs/specs/2026-12-06-export-ipa.md)

Two findings from the explore pass that change the work:
- **A zip writer already exists.** `host/Sources/ZipWriter.swift` has a stored-only `ZipWriter.archive(_:) -> Data` and `CRC32`, with no callers and no tests. The spec says the repo has none. Step 1 moves and hardens it instead of writing a new one.
- **The source bundle:** the "Build this app first" rule is `isInstalled(project.bundleID)` (`RunLink.swift:44`). `launchInstalled` reads `<installRoot>/Applications/<bundleID>.app` through `GuestInstaller.installed(bundleId:) -> InstalledApp` (`appURL`, `buildNumber`). The export starts from that same `InstalledApp`.

All EditRunKit tests run with `cd host/EditRunKit && swift test --filter <Suite>` and use Swift Testing.

## Steps

**1. Zip writer in EditRunKit**
- Files: move `ZipWriter` and `CRC32` to `host/EditRunKit/Sources/EditRunKit/Support/Zip/ZipWriter.swift` (public) and delete the host copy.
- Change `archive -> Data` to streaming: `ZipWriter.write(_ entries: [Entry], to url: URL) throws`, using a `FileHandle`, reading each file's data once for its CRC and payload, and running offset checks before the existing `tooLarge` (no ZIP64) limits are hit. Keep the fixed DOS time and the Unix mode in the external attributes.
- Failing tests (`ZipWriterTests`):
  - `CRC32.checksum("123456789") == 0xCBF43926`.
  - On macOS, write a file entry (executable) and a directory entry, then run `/usr/bin/unzip -t` through `Process`: it exits 0.
  - `/usr/bin/zipinfo` shows `-rwxr-xr-x` for the executable.
  - `/usr/bin/ditto -x -k` round-trips the bytes exactly. This is the same reader family as iOS.
  - A UTF-8 name such as `Café.app/…` survives.
  - Mark the suite `.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip"))`.
- Verify: `swift test --filter ZipWriterTests`.

**2. Bundle walker**
- File: `Support/Zip/BundleZipEntries.swift`. Interface: `BundleZipEntries.entries(of root: URL, under prefix: String) throws(BundleZipError) -> [ZipWriter.Entry]`.
- It walks the bundle in a sorted, deterministic order, emits directory entries, and keeps +x from `posixPermissions`. It rejects symlinks at the root and inside the tree, using the `isSymbolicLinkKey` resource value, not the resolved path.
- Failing tests:
  - The layout comes out as `Payload/X.app/`, `Payload/X.app/X` (mode 755) and `Payload/X.app/Info.plist`.
  - A symlink inside the tree throws `.symlink(path)`.
  - A symlinked root throws.
  - An empty subfolder is kept.
- Verify: `swift test --filter BundleZipEntriesTests`.

**3. Plist patch, icons and usage strings (pure)**
- File: `Build/ExportPlist.swift`.
  - `ExportIcon.files: [(name: String, pixels: Int)] = [("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180)]`.
  - `ExportPlist.patched(_ plist: [String: Any], displayName: String, bundleVersion: String, usageDescriptions: [String: String]) -> [String: Any]`. It sets `CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconFiles = ["AppIcon60x60"]`, `CFBundleDisplayName`, `CFBundleShortVersionString "1.0"`, `CFBundleVersion`, and merges in the usage strings. It keeps `CFBundleIdentifier` and every other key.
  - `ExportPlist.usageDescriptions(from info: [String: Any]) -> [String: String]` keeps only keys matching `NS*UsageDescription` with non-empty string values.
- Usage strings, one source of truth: the host passes in `Bundle.main.infoDictionary` at runtime. Today those come from `host/project.yml` through `host/Info.plist`, so nothing is copied into Swift and nothing can drift.
- Sync guard, failing test `HostUsageStringsTests`: parse `host/Info.plist` with a path built from `#filePath`, and assert that `usageDescriptions(from:)` returns all 14 keys. The key list is pinned in the test, so a key dropped from the host fails loudly. The test also checks that `host/project.yml` contains each key (simple line match), which catches an Info.plist that wasn't regenerated.
- Failing tests (`ExportPlistTests`): icons present, display name, versions, usage keys merged, bundle ID unchanged, non-usage keys filtered out.
- Verify: `swift test --filter "ExportPlistTests|HostUsageStringsTests"`.

**4. Build counter**
- Source: the global monotonic `UserDefaults` key `guestBuildNumber` (`ProjectBuildModel.swift:88`), which the packager writes into the installed plist. `InstalledApp.buildNumber` reads it back.
- Gap: re-exporting the same build would repeat the version.
- File: `Build/ExportVersion.swift`, `ExportVersion.bundleVersion(buildNumber: Int, exportSequence: Int) -> String` returning `"N.M"`. Here M is a per-project counter, `ProjectStore.nextExportSequence(_ id: UUID) throws -> Int`, persisted in `export-sequence.json` in the project folder, so it is deleted with the project.
- Failing tests:
  - Two consecutive exports of the same build compare higher with `compare(.numeric)`.
  - A new build with M reset to 1 is still higher than the previous `N.M`.
  - The counter survives a reload of `ProjectStore`.
- Verify: `swift test --filter ExportVersionTests`.

**5. IPAExporter (orchestration, in EditRunKit)**
- File: `Build/IPAExporter.swift`.

  ```swift
  struct IPAExporter {
      exportsDir: URL
      fileManager: FileManager
      icons: (Int) throws -> Data  // injected
      usage: [String: String]
  }
  ```

  `export(app: URL, appName: String, bundleVersion: String) throws(ExportError) -> URL`
- Sequence:
  1. Clear `exportsDir` (stale exports).
  2. Copy into `exportsDir/.staging-<uuid>/Payload/<safeName>.app`.
  3. Check the executable is Mach-O `MH_EXECUTE` (filetype 2). Reuse the header reader in `MachOHash.swift` if one fits; otherwise read 16 bytes.
  4. Patch the copy's plist.
  5. Write the icon PNGs.
  6. Walk and zip to `exportsDir/<safeName>.ipa`.
  7. Always remove the staging folder.
- `ExportCache.remove(appName:in:)` handles project deletion. `safeName` strips `/`, `:` and leading dots, and falls back to the module name.
- Failing tests, with a fake `.app` in a temp folder:
  - The original bundle is byte-identical after export (directory hash before and after).
  - The `.ipa` passes `unzip -t` and has the plist keys and icons.
  - Staging is gone after success and after an injected icon failure.
  - Stale exports are deleted.
  - An `MH_DYLIB` header throws `.notStandalone`.
  - A missing app throws `.needsBuild`, which maps to `RunLinkError.needsBuildMessage`.
- Verify: `swift test --filter IPAExporterTests`.

**6. Export availability rule**
- File: `RunLink/ExportAvailability.swift`, `ExportAvailability.state(isInstalled: Bool, isAgentRunning: Bool) -> .available | .needsBuild | .agentRunning`. Takes the same `isInstalled` input as `RunLinkResolver`.
- Failing tests: disabled with no build; disabled while the agent runs; enabled otherwise.
- Verify: `swift test --filter ExportAvailabilityTests`.

**7. Host wiring** (UI glue, TDD-exempt)
- `AppIconRenderer.pngData(for:pixelSize:)` in `host/Sources/UI/AppIconRenderer.swift`. The existing 1024 px path calls it.
- New `host/Sources/UI/ExportModel.swift`, `@MainActor @Observable`, with phases `.idle`, `.exporting`, `.failed(String)` and `.ready(URL)`.
  - It runs `IPAExporter` off the main actor, with icons pre-rendered on the main actor (`ImageRenderer` needs it).
  - Exports go to `Caches/Exports`.
  - It is injected through `env` so demo scenes can pass a fake.
- Project delete path (`ProjectListView` delete action, wherever it calls `store.delete`): add `ExportCache.remove(appName:)`.
- Verify: `heavy scripts/build-host.sh`, in the background.

**8. Sheets and menus** (UI, TDD-exempt)
- New `host/Sources/UI/ExportToSideStoreSheet.swift`:
  - the two spec lines verbatim;
  - an **Export** button;
  - a `ProgressView` while exporting;
  - a one-line error.
  - On `.ready` it presents the share sheet.
- Move the `UIActivityViewController` wrapper from `App.swift:302` to `host/Sources/UI/ActivityView.swift` and reuse it.
- Menu items:
  - "Export to SideStore…" in the project ⋯ menu (`ProjectView.swift:191`, after Add to Home Screen) and in the Apps tile context menu (`AppsHomeView.swift:135`).
  - Both use `.disabled(ExportAvailability.state(...) != .available)`, with `isAgentRunning` from `env.agentChats.isRunning(projectID:)`.
- Verify: build, then step 9's screenshots.

**9. Demo scenes** (UI, TDD-exempt)
- Add `export-sheet`, `export-sheet-progress` and `export-sheet-error` to `UIDemo.Scene` (`UIDemo.swift:10`), with drive flags the same way `addToHome` has them (`:84`, `:118`, `:170`).
- New `scripts/sim-export-screens.sh`, cloned from `sim-home-shortcuts-screens.sh`: light, dark and AX5, written to `work/dist/screens/export-*.png`.
- Verify: run the script, then inspect the PNGs at native size.

**10. Export e2e**
- `host/Sources/ExportE2E.swift`: a `#if DEBUG` `ScriptedScenario` with flag `-export-e2e`, registered in `EditorRootView.swift:97`.
  - It creates the demo project, builds it, **launches it once** so it hits the real LiveContainer load, then exports.
  - It copies the `.ipa` and `export-e2e.json` into `Documents/export-e2e/`, then writes `DONE`.
- `scripts/sim-export-e2e.sh`, following the `sim-frameworks-e2e.sh` pattern:
  - poll for `DONE`, then unzip into a fresh `work/dist/sim-runs/export-e2e/unzipped/`;
  - `unzip -t`;
  - exactly one `Payload/*.app`;
  - `otool -hv <exe>` shows `EXECUTE`;
  - `plutil -extract` checks `CFBundleDisplayName`, `CFBundleVersion` (`N.M`) and `CFBundleIcons…CFBundleIconFiles`;
  - every `NS*UsageDescription` value equals the installed host app's Info.plist (`simctl get_app_container … app`);
  - both icons exist with `sips -g pixelWidth` 120 and 180;
  - `zipinfo` shows the executable at 755.
- Any check that fails exits non-zero.
- Verify: `heavy scripts/sim-export-e2e.sh`, in the background.

**11. Integration gate**
- Full `swift test`, the host build, steps 9 and 10, and a review dispatch.
- Add the spec's five device questions to Evan's retest list (`work/dist/s15-retest.md`); device testing is batched.

## Risks and open questions

1. **LiveContainer may patch the installed copy in place.** LiveContainer historically rewrites `MH_EXECUTE` to `MH_DYLIB` on disk and adds `LC*` plist keys. If so, the "same bundle `launchInstalled` uses" is no longer standalone.
   - Step 5 refuses `MH_DYLIB`, and step 10 runs the app before exporting to catch it on the simulator.
   - If it does happen: either source from the build output (`GuestPackage.appPath`), or un-patch the header in the copy. That is the orchestrator's call, and the spec would change.
2. **Re-exporting the same build.** The spec says "each export is newer". Step 4's `N.M` adds a small per-project counter. The alternative is plain `N`, where a re-export of an unchanged build keeps the same version, and whether SideStore accepts that is unknown.
3. **iPad icons.** `UIDeviceFamily` is `[1,2]`, but the spec asks only for 120 and 180 px. On iPad the app would show a blank icon. The planned follow-up is 152 and 167 px under `CFBundleIcons~ipad`.
4. **The Info.plist edit breaks the ad-hoc signature.** This is fine as long as SideStore re-signs, which is the assumption the device test checks.
5. **Memory.** The streaming write keeps the peak at about one file at a time. A debug executable can still be tens of MB.
6. **Same-name projects** share `Exports/<Name>.ipa`. Because every export clears the folder first, the only effect is that deleting one project can delete the other's cached export. That is harmless.

## Resolved (orchestrator, 2026-12-06)
- **Risk 1:** if step 10 shows LiveContainer patched the installed copy (MH_DYLIB, or LC* keys in the plist), stop and report before working around it. The orchestrator decides the source bundle.
- **Risk 2:** keep the `N.M` scheme from step 4.
- **Risk 3:** add the iPad icons, `AppIcon76x76@2x.png` (152 px) and `AppIcon83.5x83.5@2x.png` (167 px), under `CFBundleIcons~ipad`, and check them in step 10.
