# Resources: folder assets, localization, package Bundle.module

Status: approved by Evan, 2026-12-10

## Goal

Guest apps can ship assets in folders, be localized, and use Swift packages that bundle resources. All three ship as one feature in three phases; phases 2 and 3 build on phase 1's relative paths.

## Today

- Assets are flat names in `<project>/Assets/`. `AssetName.isPlainName` (`Assets/AssetName.swift:46-78`) allows no `/`. The same check guards attachments and agent tool inputs.
- `ProjectAssetStore.list()` is non-recursive. `GuestBundleAssembler` copies each asset to the bundle root by `lastPathComponent`.
- The guest `Info.plist` (`host/Sources/GuestPackager.swift:74-92`) has no `CFBundleDevelopmentRegion` or `CFBundleLocalizations`.
- Package targets with `resources:` are refused (`Packages/TargetValidator.swift:105`). Non-Swift files in a target are silently ignored.
- In LiveContainer, `Bundle.main` is the guest `.app`. `Bundle.main.url(forResource:)` is tested on device; `.lproj` lookup and nested bundles are not.

## Phase 1: folder assets

- An asset path is a relative path of 1 to 4 components. Each component follows today's plain-name rules, except that folders have no extension requirement. No `..`, `.`, empty components, leading dots or symlinks.
- Collisions are checked case-insensitively on the full path, and a file and a folder cannot share a path.
- Allowed asset extensions gain `.strings`, `.stringsdict` and `.xcstrings`.
- A new relative-path validator is used for assets only. `isPlainName` stays as is for attachments.
- `list()` walks recursively and returns relative paths. `assetOrder` stores relative paths, and existing flat projects load unchanged.
- The assembler copies each asset to the same relative path inside the `.app`.
- Reserved top-level names are the executable, `Info.plist`, `_CodeSignature`, `Frameworks`, and any name ending in `.bundle` (reserved for package bundles). Writing to one fails with a clear error.
- Agent tools (`write_asset`, `read_file`, `delete_file`, `download_asset`, `add_to_app`, `list_files`) accept paths. Writing to a path creates its folders. Removing the last file in a folder removes the folder.
- The prompt changes from "flat names" to "paths, up to 4 levels; files keep their folders in the bundle". Its example is `Bundle.main.url(forResource: "click", withExtension: "caf", subdirectory: "Sounds")`.

**Files list UI**
- Folders show as collapsible rows (`DisclosureGroup`), sorted folders-first, Files-app style.
- The context menu adds **New Folder** and **Move to…** (a folder picker). Rename and delete work on folders too. Deleting a non-empty folder asks for confirmation.

## Phase 2: localization

- The agent writes `Localizable.xcstrings` by default, at the asset root or in folders. Hand-written `<lang>.lproj/<Table>.strings` and `.stringsdict` files are also accepted and copied as-is.
- **The `.xcstrings` compiler** is pure Foundation and runs inside the assembler, so asset-only edits keep the fast repackage path.
- Each catalog `<Table>.xcstrings` becomes `<lang>.lproj/<Table>.strings`, plus `<lang>.lproj/<Table>.stringsdict` when it has plurals. Output goes next to the catalog's folder in the bundle, and the `.xcstrings` file itself is not copied.
- The compiler supports `stringUnit` values and `plural` variations (zero/one/two/few/many/other), including plurals inside `substitutions`.
- It rejects `device` variations with an error naming the key and the file. It skips entries in `state: "new"` that have no value.
- A key with no translation in a language falls back to the source language at run time, as on a normal build.
- **Info.plist:**
  - `CFBundleDevelopmentRegion` is the source language of the project's `Localizable.xcstrings` if there is one, else `en`.
  - `CFBundleLocalizations` lists every language that has an `.lproj` folder after compiling.
  - Both keys are set in the guest `Info.plist` and kept on export.
- **Errors:** a malformed catalog fails the build with the file name and the parser's reason, shown like a compile error so the agent can fix it.
- **Prompt:** tells the agent to localize with `Localizable.xcstrings` and `String(localized:)` / `Text("key")`. It lists the supported subset.

## Phase 3: package resources and Bundle.module

- The manifest interpreter reads `resources:` rules, `.process(path)` and `.copy(path)`, plus the package's `defaultLocalization`. `hasResources` is no longer a rejection.
- **Allowed** resources are any asset-whitelist file type and `.lproj` folders.
- **Still rejected**, with today's message: `.xcassets`, `.xib`, `.storyboard`, `.metal`, `.xcdatamodel*`.
- Non-Swift files not covered by a rule are still ignored, as SwiftPM does.
- **Bundle layout:** each target with resources gets `<Package>_<Target>.bundle/` at the `.app` root.
  - The bundle contains a generated `Info.plist` with `CFBundleIdentifier` set to `<guest bundle id>.<Package>.<Target>`.
  - When the package sets `defaultLocalization`, the plist also sets `CFBundleDevelopmentRegion`.
  - `.process` copies files flat to the bundle root and compiles `.xcstrings` as in phase 2. `.copy` keeps the directory as-is.
- **Accessor:** for each such target the build adds a generated source file to the target's sources at `PackageBuildPlan.steps` (`Packages/PackageBuildPlan.swift:200-230`). It defines `extension Foundation.Bundle { static let module: Bundle }`, resolving `Bundle.main.bundleURL/<Package>_<Target>.bundle`. A missing bundle traps with the bundle name in the message, as SwiftPM's does.
- **Cache key:** includes the accessor text and a fingerprint of the target's resource files.
- **Export:** carries package bundles unchanged. They are inside the `.app` that gets zipped.

## Testing

- **Unit:**
  - the path validator (traversal, depth, case collisions, file/folder clash, reserved names)
  - recursive `list()` and loading old flat projects
  - assembler layout
  - `.xcstrings` compiler fixtures (simple, plurals, substitutions, missing translation, device variation rejected, malformed JSON)
  - Info.plist keys
  - manifest resource rules
  - accessor generation and cache-key changes
- **On-device E2E** (added to the existing AgentE2E probes, run in Evan's end-of-batch device pass):
  - a folder asset loaded with `subdirectory:`
  - `Text("key")` showing a non-English value with the app language overridden
  - a plural string
  - a package resource read through `Bundle.module`

## Out of scope

- Folders for Swift source files.
- Asset catalogs, storyboards, Metal and Core Data models.
- In-app editing of translations. The agent and hand-edited files are the only authors.
- Localized `InfoPlist.strings` (app name and usage strings).
- Per-app usage strings.
