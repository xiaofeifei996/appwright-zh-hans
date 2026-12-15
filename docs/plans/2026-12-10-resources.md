# Plan: resources (folder assets, localization, package Bundle.module)

Spec: `docs/specs/2026-12-10-resources.md`. The spec wins any conflict.

## Corrections to the spec's assumptions (verified in code)

- **The "Files list" UI is `UI/AssetsSheet.swift`.** `assetsSection` renders it, and the actions live in `UI/ProjectEditorModel.swift:69-120`. `UI/FileListView.swift` only shows the Swift tabs plus an Assets chip. Assets have no rename today, so phase 1 adds rename for files and folders.
- **The flat-name rule has more callers:**
  - `Assets/AssetDownloader.swift:70`
  - `Agent/ProjectToolExecutor+Attachments.swift:39` (`as`)
  - `Agent/ProjectToolExecutor+Grep.swift:18`
  - `Assets/AssetImporter.swift:26`
  - `AgentTools.swift:348-394`

  `ProjectAttachmentStore` keeps `isPlainName`.
- **The Info.plist has to be written last.** `GuestPackager.infoPlist` serializes it before assembly, but `CFBundleLocalizations` is only known after the catalogs compile. The assembler therefore takes `[String: Any]` and writes the plist last.
- **Packaging runs on every build, including the compile-reuse path** (`BuildService.swift:294-305`). `PackageBuildPlan` is in scope there, so package bundles are laid out at package time from the plan.
- **`PackageBuildRunner.swift:47-82` already writes generated files into `step.directory`** (module maps). The accessor source is written the same way.
- **The prompt is frozen per thread** (`AgentPrefix`). Prompt changes reach new chats only.
- **The simulator's stub guest runs no code.** Simulator checks inspect the packaged `.app`; run-time checks happen on device only.

## Commands

Tests use Swift Testing in `host/EditRunKit/Tests/EditRunKitTests/`. Testable logic goes in EditRunKit; `host/Sources` only wires it up.

- **Targeted:** `cd host/EditRunKit && swift test --filter <Suite>`
- **Merge gate** (check the load average first; run heavy jobs in the background):
  - `cd host/EditRunKit && heavy swift test`
  - `cd host && xcodegen generate && heavy xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath ../work/build/dd build`
  - `scripts/sim-*.sh` E2Es against `work/sim-udid`
  - device IPA: `scripts/build-device-ipa.sh sN` (no outer `heavy`; it queues itself)

---

## Phase 1a: asset paths in the model, store, assembler and agent (commit and review)

### Step 1: `AssetPath` validator

**Files:**
- New `Assets/AssetPath.swift`.
- `Assets/AssetName.swift`: add `strings`, `stringsdict` and `xcstrings` to `AssetKind.extensions` as `.text`. `isPlainName` is unchanged.

**Interface:**
```swift
AssetPath.validate(_ path: String, existingFiles: [String], existingFolders: [String], swiftFiles: [String],
                   executableName: String?) -> Result<AssetName.Validated, ToolInputError>
```

**Rules:**
- A path has 1 to 4 components separated by `/`. Empty components are rejected.
- Each component follows the `isPlainName` character rules, so `.`, `..` and leading dots fail.
- Only the last component needs an allowed extension. Folders may contain dots (`fr.lproj`, `zh-Hans.lproj`).
- Collisions are checked case-insensitively on the full path. Overwriting a file reuses its existing spelling.
- A file can't equal an existing folder, and no prefix of the path can be an existing file.
- The Swift-file clash check applies only to single-component paths.
- These top-level names are reserved, case-insensitively: `executableName`, `Info.plist`, `_CodeSignature`, `Frameworks`, and anything ending in `*.bundle`. Errors name the path and the reason.
- `validateFolder(_:existing…)` applies the same rules with no extension check. New Folder, Rename and Move use it.

**Tests (red first):** `Assets/AssetPathTests.swift`
- `acceptsNestedPathUpToFourLevels`
- `rejectsFiveLevels`
- `rejectsTraversal` (`..`, `.`, `a//b`, `/a`, `a/`, `.hidden/x.png`)
- `folderNeedsNoExtension`
- `caseInsensitiveCollisionReusesSpelling`
- `fileCannotShadowFolder`
- `folderCannotShadowFile`
- `reservedTopLevelNames`
- `reservedOnlyAtTopLevel`
- `localizationExtensionsAllowed`

**Verify:** `swift test --filter AssetPathTests`

### Step 2: recursive `ProjectAssetStore`

**Files:** `Assets/ProjectAssetStore.swift` (`ProjectAsset.name` becomes the relative path) and `ProjectStore.swift:81-90` (`assetOrder` holds relative paths; old flat names stay valid).

**Store changes:**
- `list()` walks with `FileManager.enumerator`. It skips hidden entries, symlinks and anything deeper than 4 levels, keeps valid paths, and sorts them.
- New `folders()`, which includes empty folders.
- `write` and `commit(temp:as:)` create parent folders, and refuse if any existing path component is a symlink.
- `delete(name:)` prunes empty parent folders up to `Assets/`.
- New `createFolder(_:)`.
- New `move(from:to:)`, which also renames. It refuses a case clash or a move into the item's own descendant.
- New `deleteFolder(_:)`, which deletes recursively.

**Tests (red first):** extend `ProjectAssetStoreTests` and `ProjectStoreTests`.
- `listReturnsRelativePathsRecursively`
- `listSkipsSymlinksHiddenAndTooDeep`
- `writeCreatesFolders`
- `deletingLastFileRemovesFolder`
- `deleteKeepsNonEmptyParent`
- `moveFileAndFolder`
- `moveRejectsCaseClash`
- `moveRejectsIntoOwnDescendant`
- `totalBytesCountsNestedFiles`
- `oldFlatProjectLoadsUnchanged` (literal `project.json` fixture)
- `assetOrderKeepsNestedPaths`

**Verify:** `swift test --filter "ProjectAssetStoreTests|ProjectStoreTests"`

### Step 3: the assembler keeps relative paths

**Files:**
- `Build/GuestBundleAssembler.swift` gets the signature `assemble(executable:executableName:infoPlist: [String: Any], assets: [(path: String, url: URL)], into:)`.
- Wiring: `host/Sources/GuestPackager.swift` and `BuildService.swift:301`.

**Behaviour:**
- The plist is serialized last.
- Each asset is copied to `app/<path>`, creating folders as needed.
- The reserved-name check runs on the top-level component, as defence in depth.
- `PackagedAssets.names` holds relative paths.

**Tests (red first):** `GuestBundleAssemblerTests`
- `copiesNestedAssetsToSameRelativePath`
- `reservedTopLevelAssetFails`
- `packagedNamesAreRelativePaths`

### Step 4: agent tools take paths

**Files:**
- `Agent/AgentTools.swift`: validation, plus an `assetNameDescription` that says paths may go 4 levels deep.
- `Agent/ProjectToolExecutor.swift`: `assetListing`, `findAsset` (case-insensitive full path), `readAsset`, `deleteAsset`, and `writeAsset` (`AssetPath.validate` with the module name as the executable).
- `+Attachments.swift`: `as` may be a path.
- `+Grep.swift`: shows paths.
- `AssetDownloader.swift:70`: `name` may be a path.
- `Fixtures/tool-specs-golden.txt`: update.

**Tests (red first):**
- `writeAssetToPathCreatesFolder`
- `readFileReadsNestedTextAsset`
- `deleteFileRemovesNestedAssetAndEmptyFolder`
- `listFilesShowsPaths`
- `writeAssetRejectsTraversalAndReserved`
- `addToAppAsPath`
- `downloadAssetToPath`
- golden spec diff

**Verify:** `swift test --filter "ProjectToolExecutor|ToolValidatorTests|AssetDownloader"`

### Step 5: prompt

**File:** `Agent/AgentPrompt.swift:45,94-95`.
- Replace "flat names" with "paths, up to 4 levels; files keep their folders in the bundle".
- Use `Bundle.main.url(forResource: "click", withExtension: "caf", subdirectory: "Sounds")` as the example.
- Swift files stay flat (line 42).

**Test:** `AgentPromptTests.assetsSectionDescribesPaths`

**Phase 1a gate:**
1. `swift test --filter "Asset|ProjectStore|GuestBundle|ProjectToolExecutor|ToolValidator|AgentPrompt"`
2. `review.security`, covering path validation and symlinks.
3. Commit `feat: folder assets`.

## Phase 1b: folder tree in the Assets sheet (commit and review)

### Step 6: `Assets/AssetTree.swift`

```swift
AssetTree.build(files: [ProjectAsset], folders: [String]) -> [AssetNode]
// .folder(path, children) | .file(ProjectAsset)
```

Folders sort first, then files. Within each group, names use `localizedStandardCompare`.

**Tests:** `AssetTreeTests`
- `foldersFirstThenFiles`
- `emptyFolderAppears`
- `nestedOrdering`
- `naturalNumberSort`

### Step 7: UI

**Files:**
- `UI/AssetsSheet.swift`: one `DisclosureGroup` per folder.
- `UI/ProjectEditorModel.swift`: `createFolder`, `moveAsset(_:to:)`, `renameAsset(_:to:)`, `deleteFolder`. Each goes through the store, then calls `refreshAssets()`.
- New `UI/AssetFolderPicker.swift`: the Move to… sheet. It lists the root and every folder except the item itself and its descendants.

**Context menu:**
- **New Folder:** asks for a name, then creates the folder in the pressed folder, or at the root.
- **Move to…:** opens the folder picker.
- **Rename…:** for files and folders, validated with `AssetPath`.
- **Delete:**
  - A file asks for confirmation, as today.
  - An empty folder is deleted without asking.
  - A non-empty folder asks: "Delete "X" and its N files?"

Every menu item is disabled while the agent works (`isLocked`). This step is a TDD exception because it is SwiftUI wiring; the logic is tested in steps 2 and 6.

**Screenshots** (`-ui-demo assets`):
- Seed `Sounds/click.caf`, `Decks/deck.json` and `fr.lproj/Localizable.strings`.
- Add the scenes `assets-folder-menu` and `assets-move`.
- Capture:
  - the sheet collapsed
  - the sheet expanded
  - the folder menu
  - the Move picker
  - the non-empty delete confirmation
  - AX5 Dynamic Type
- HIG-check every frame before posting.

**Phase 1b gate:**
1. Simulator build.
2. Screenshots.
3. `review`.
4. Commit `feat: folders in the Assets sheet`.

## Phase 2: `.xcstrings` compiler and localization keys (commit and review)

### Step 8: `Localization/StringsCatalogCompiler.swift`

The compiler is pure Foundation.

```swift
compile(_ data: Data, path: String) throws(CatalogError) -> CompiledCatalog
// sourceLanguage, perLanguage: [lang: (strings: Data, stringsdict: Data?)]
```

**Output:**
- `.strings` is written as a plist dictionary.
- `.stringsdict` uses `NSStringLocalizedFormatKey` and `NSStringPluralRuleType`.
  - A top-level `plural` becomes `%#@arg@`, with the value type taken from the format specifier.
  - Each entry in `substitutions` becomes its own variable, using its `argNum` and `formatSpecifier`.

**Rules:**
- A `device` variation throws `.unsupported(key:, file:)`.
- An entry with `state: "new"` and no value is skipped.
- A missing translation is left out, so the language falls back at run time.
- Bad JSON or a wrong shape throws `.malformed(file:, reason:)`.

**Fixtures:** `Fixtures/Catalogs/{simple,plurals,substitutions,missing,device,malformed}.xcstrings`

**Tests (red first):**
- `simpleStringUnits`
- `pluralsEmitStringsdict`
- `substitutionPlurals`
- `missingTranslationOmitted`
- `newStateWithoutValueSkipped`
- `deviceVariationRejectedNamingKeyAndFile`
- `malformedJSONNamesFileAndReason`
- `pluralResolvesThroughBundle`: writes a temp `en.lproj`, then checks that `Bundle(url:)` plus `localizedStringWithFormat` give "1 item" and "2 items".

### Step 9: the assembler compiles catalogs and sets the plist keys

**Catalogs:**
- `<dir>/<Table>.xcstrings` compiles to `app/<dir>/<lang>.lproj/<Table>.strings`, plus `.stringsdict` when the catalog has plurals.
- The `.xcstrings` file itself is not copied.
- Hand-written `.lproj` files are copied as-is.
- If compiled output would overwrite an asset, the build fails and names both files.

**Plist keys:**
- `CFBundleDevelopmentRegion` is the source language of the root `Localizable.xcstrings`. If there is none, it uses the first `Localizable.xcstrings` in path order, else `en`.
- `CFBundleLocalizations` is the sorted, deduplicated list of `.lproj` languages in the `.app`, excluding package bundles. The key is left out when the list is empty.

**Tests:**
- `catalogCompiledBesideItsFolder`
- `catalogNotCopied`
- `handWrittenLprojCopied`
- `developmentRegionFromSourceLanguage`
- `developmentRegionDefaultsToEn`
- `localizationsListEveryLproj`
- `compiledOutputClashFails`
- `ExportPlistTests.keepsLocalizationKeys`, which pins the requirement.

### Step 10: catalog errors read like compile errors

- `BuildFailureMapping.diagnostics(for:)` is added to EditRunKit.
- `host/Sources/BuildService.swift:313` maps `GuestBundleAssembler.Failure.catalog` to `.compileFailed`.
- The failure produces `Diagnostic(file: "Assets/<path>", line: 0, severity: .error, message: reason)`.
- Other packaging failures stay `.packageFailed`.

**Tests:**
- `malformedCatalogBecomesDiagnostic`
- the build-result formatter renders it

### Step 11: prompt

The prompt covers:
- localizing with `Localizable.xcstrings` and `String(localized:)` / `Text("key")`
- the supported subset: `stringUnit`, `plural` (zero/one/two/few/many/other), and plurals inside `substitutions`
- that `device` variations are not supported
- that hand-written `.lproj` files are accepted

**Test:** `AgentPromptTests.localizationGuidance`

**Phase 2 gate:**
1. `swift test --filter "Catalog|GuestBundle|ExportPlist|BuildFailure|AgentPrompt"`
2. `review`.
3. Commit `feat: localization (.xcstrings)`.

## Phase 3: package resources and `Bundle.module` (commit and review)

### Step 12: manifest

**Files:** `Packages/PackageManifest.swift`, `Packages/ManifestInterpreter.swift:187`

**Changes:**
- `Target.resources: [ResourceRule]` (`.process(String)` or `.copy(String)`). `hasResources` becomes a computed property.
- `PackageManifest.defaultLocalization: String?` accepts both `"en"` and `.init("en")`.
- These are added to `settings.unsupported`:
  - other rules (`.embedInCode`)
  - `.process` with a `localization:` argument

**Tests:**
- `readsProcessAndCopyRules`
- `readsDefaultLocalization`
- `unknownResourceRuleUnsupported`

### Step 13: validator

**File:** `Packages/TargetValidator.swift:105-110`

**Changes:**
- Drop the `hasResources` rejection.
- Each rule path must exist and stay inside the target directory.
- Walking a rule skips hidden files and symlinks.
- Each file must use a whitelist extension or sit under `<lang>.lproj/`.
- Keep today's message for `.xcassets`, `.xib`, `.storyboard`, `.metal` and `.xcdatamodel*`.
- Reject other files under a rule by name.
- Files that no rule covers are still ignored.
- Add `ValidatedTarget.resources: [ResolvedResource(source:, destination:, isCopy:)]`:
  - `.process` flattens files to the bundle root and keeps `<lang>.lproj/<file>`.
  - `.copy(dir)` keeps `dir/…`.
- A name clash after flattening is rejected.

**Tests:**
- `processResourcesAccepted`
- `copyKeepsDirectory`
- `lprojAccepted`
- `xcassetsStillRejectedWithTodaysMessage`
- `unknownTypeUnderRuleRejected`
- `uncoveredNonSwiftIgnored`
- `rulePathOutsideTargetRejected`
- `flattenClashRejected`

### Step 14: plan, accessor and cache key

**Files:** `Packages/PackageBuildPlan.swift:200-230`, `Packages/PackageBuildRunner.swift`, new `Packages/ResourceAccessor.swift`

**Accessor:**
- It defines `extension Foundation.Bundle { static let module: Bundle }`.
- It resolves `Bundle.main.bundleURL/<P>_<T>.bundle`.
- If the bundle is missing, it calls `fatalError` with the bundle name and path.

**Plan and runner:**
- `PackageBuildStep.resourceBundle: ResourceBundleSpec?` holds name, files, defaultLocalization and accessorSource.
- `sources` gains `directory/resource_bundle_accessor.swift`, which the runner writes before compiling.
- The key salt adds the accessor text and a `SourceDigest` of the resource files (destination plus contents).
- `PackageBuildPlan.resourceBundles` lists the bundles.

**Tests:**
- `targetWithResourcesGetsAccessorSource`
- `accessorNamesBundle`
- `keyChangesWhenResourceChanges`
- `keyChangesWhenAccessorChanges`
- `noResourcesNoAccessor`
- `runnerWritesAccessorBeforeCompile`

### Step 15: bundle layout

**Files:** `GuestBundleAssembler` gains `resourceBundles` and `bundleID`. `GuestPackager.swift` and `BuildService.swift:296-302` pass `plan.resourceBundles` on both the compile and the reuse paths.

**Layout:**
- Each bundle is written to `app/<P>_<T>.bundle/`.
- The bundle's Info.plist contains:
  - `CFBundleIdentifier = <guest id>.<P>.<T>`, sanitized for the bundle ID only
  - `CFBundlePackageType BNDL`
  - `CFBundleDevelopmentRegion`, when the package sets `defaultLocalization`
- `.process` resources are flattened, and their `.xcstrings` files are compiled into the bundle's `.lproj` folders.
- `.copy` resources keep their tree.
- Export needs no change.

**Tests:**
- `packageBundleLaidOutAtRoot`
- `bundlePlistIdentifierAndRegion`
- `processFlattensAndCompilesCatalog`
- `copyKeepsTree`
- `bundleLocalizationsNotInAppList`

**Phase 3 gate:**
1. `swift test --filter "Manifest|TargetValidator|PackageBuild|GuestBundle"`
2. `scripts/sim-package-build.sh` with the new fixture.
3. `review.security`, because untrusted package paths are copied into the `.app`. If it stalls, fall back to an Opus review.
4. Commit `feat: package resources and Bundle.module`.

## Step 16: on-device E2E probes (with phase 3)

**Files:**
- `host/Sources/AgentE2E.swift`, plus verdict types and tests in EditRunKit.
- A new vendored fixture package, `host/Resources/PackageFixtures/GreetKit`, served by the stub resolver. It has `.process("Resources")`, `greeting.txt`, `en`/`fr` `.lproj` and `defaultLocalization: "en"`.

**Scripted turns:**
1. `write_asset Decks/deck.json`. The app loads it with `subdirectory:`.
2. `write_asset Localizable.xcstrings` with en and fr, a greeting, and an `items` plural. The app shows `Text("greeting")` and `String(localized: "\(n) items")`.
3. `add_package GreetKit`. The app shows text read through `Bundle.module`.

**Packaged-app checks** (simulator and device):
- `Decks/deck.json` is present.
- `fr.lproj/Localizable.strings` and `fr.lproj/Localizable.stringsdict` are present, and the `.xcstrings` file is not.
- `CFBundleLocalizations` is `[en, fr]` and `CFBundleDevelopmentRegion` is `en`.
- `GreetKit_GreetKit.bundle/Info.plist` and `greeting.txt` are present.

**Run-time checks** (device only):
- the deck count
- the French greeting
- "1 item" / "2 items"
- the GreetKit text

Add these to `work/dist/s15-retest.md`.

## Risks

- **Swift 6 and `static let module: Bundle`.** This depends on `Bundle` being Sendable. Test the accessor with a fixture target in Swift 6 mode. If it fails, use SwiftPM's generated form for Swift 6.
- **Missing-translation fallback.** This relies on Foundation falling back to the development-region table. If the device probe shows the raw key, emit the source value into every language. That is a spec change.
- **`.lproj` folders and nested bundles in LiveContainer are untested.** The device probes are the first proof.
- **Package names with characters invalid in a bundle ID.** Sanitize them in `CFBundleIdentifier` only; the folder name stays exact.
- **UTF-16 hand-written `.strings` files may fail the text content check.** This is accepted; the agent writes UTF-8.

## Decisions on the planner's open questions (orchestrator, 2026-12-10)

1. **Language override for the device probe:** seed `AppleLanguages = ["fr"]` in the guest container's preferences plist before launch. If LiveContainer's container path makes that unworkable, fall back to a `localizedString` comparison and note that `Text("key")` was not tested literally.
2. **Compiled catalog output that clashes with a hand-written `.lproj` file:** fail the build and name both files.
3. **Files under `.copy(dir)` that aren't on the whitelist:** reject them. The spec limits resources to whitelist types and `.lproj`.
4. **Catalog failures:** report them as `.compileFailed`, so the agent's fix loop handles them like compile errors.
