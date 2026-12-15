# Project import — implementation plan

Spec: `docs/specs/2026-12-11-project-import.md`. If this plan and the spec disagree, the spec wins. This plan adds nothing beyond the spec. Where the spec left something open, it is listed under **Open questions** at the end, with a recommended default.

## Ground rules
- New logic goes in `host/EditRunKit/Sources/EditRunKit/Import/`. Its tests go in `host/EditRunKit/Tests/EditRunKitTests/Import/` and use Swift Testing (`@Test`, `#expect`).
- Targeted check for each step: `cd host/EditRunKit && swift test --filter <Suite>`.
- Full suite, once, at the gate: `heavy swift test --package-path host/EditRunKit`, started with `run_in_background`.
- Tests make no real network calls. Fetches go through the injected `AssetFetching`/`GuardedFetch`. Header and redirect behaviour is tested with a `URLProtocol` stub (copy the pattern of `FirehoseProtocol` in `Tests/EditRunKitTests/Assets/URLSessionAssetFetcherTests.swift:63`).
- Temp dirs follow the existing pattern, `FileManager.default.temporaryDirectory/<Suite>-<UUID>`, and each test removes its own.
- Limits are injected, so the bomb and over-limit tests use small caps and stay fast. No test inflates 150 MB.
- Every step ends with a commit.

## Facts verified (the plan relies on these)
- **Project manifest.** `ProjectStore.create` (`ProjectStore.swift:28`) mints `studio.blackpaw.guest.p<8 hex>`, and `OrphanSweep` parses that pattern. `Project.bundleID` is a `let` and is already the base ID; the SideStore suffix is added at install time, not stored. `BuildSettings` and `allowedDomains` live inside `project.json`.
- **Checkpoints.** `AgentSnapshotStore` (`Agent/AgentSnapshotStore.swift`) snapshots the `.swift` sources, `Assets/` and `Packages.resolved`. It does **not** snapshot `agent/notes.md` or any `project.json` field. `restore(id:)` (:206) first takes a `.beforeRestore` checkpoint. `CheckpointKind` has three cases: `agent`, `manual`, `beforeRestore`. There is no checkpoint API at the `ProjectStore` level.
- **Package pins file.** The project file is `Packages.resolved` (Appwright's format: requirements plus pins, products and dependencies). It is not SwiftPM's `Package.resolved`, which uses a different format. Share Source round-trips `Packages.resolved`. A best-effort import reads SwiftPM's `Package.resolved` as a source of pins.
- **Agent notes.** Notes live at `<dir>/agent/notes.md` (`ProjectNotes.swift:22`), so `SourceArchive.swift:54-57` reads the right path. That is not a bug.
- **`ZipReader`** (`SDK/Import/ZipReader.swift`, internal):
  - streams deflate output and checks CRC and declared size;
  - refuses encrypted entries, ZIP64 and multi-disk archives;
  - exposes `mode`, from which symlinks can be detected;
  - has no traversal check and no cap on total extracted bytes.
- **`GuardedFetch` / `GuardedHops`** follow redirects hop by hop and run `AssetURLGuard` on every hop. `AssetFetching.get(_:maxBytes:)` takes no headers today.
- **`PackageArchive.extract`** strips the single top-level folder and skips symlinks.
- **Keychain.** The host's `Sources/Agent/KeychainKeyStore.swift` implements `AgentKeyStoring`. The Settings hub is `Sources/UI/Settings/SettingsRootView.swift`, and `KeyScreen.swift` is the existing key-entry screen.
- **UI.**
  - `ProjectListView.swift`: toolbar :274-281, empty state :263-271, create :306.
  - File import with security-scoped access: `SDKSetupModel.swift:236-237`.

## Steps

### 1. Manifest v2 and `Project.origin` (independent)
- **Files:** `Support/Zip/SourceArchive.swift` (`SharedProjectManifest`), `Project.swift`.
- **Changes:**
  - Add `formatVersion: 2` and these optional fields: `displayName`, `bundleID`, `build`, `allowedDomains`, `fileOrder`, `assetOrder`, `origin`.
  - Add a `ProjectOrigin {repo, ref, sha, subdir?}` type, and an optional `origin` on `Project` read with `decodeIfPresent`.
  - The decoder uses `decodeIfPresent` for every field except `name`. A missing `icon` falls back to `.derived(from: name)`.
- **Failing tests first** (`SharedProjectManifestTests`):
  - v2 encodes every field;
  - v1 JSON (only name, icon and template) decodes, with `formatVersion` 1 and the other fields nil;
  - unknown keys are ignored;
  - a `Project` without `origin` decodes, and a `Project` round-trips through encoding with `origin` set.

### 2. Guarded zip extractor (independent; send to **review.security**)
- **Files:**
  - new `Import/ProjectZipExtractor.swift` and `Import/ImportLimits.swift`;
  - `ZipReader.swift`: add a `Failure.encrypted(String)` case so the error names the entry, and update the SDK callers that switch on `Failure`.
- **Behaviour.** `extract(zip:to:limits:) throws(ProjectZipError)`. The typed error names the offending entry. It:
  - checks the compressed file size (25 MB) before parsing;
  - passes `ZipReader.Limits(maxEntries: 10_000, …)`;
  - for each entry, rejects an absolute path, a `..` or `.` component, a NUL, a symlink (from `mode`), an encrypted entry, a case-insensitive duplicate path, and a file/folder clash at the same path;
  - keeps a running total of extracted bytes in the emit closure and throws once it passes 150 MB, so the cap holds while inflating, not just against declared sizes;
  - writes to a temp dir next to the destination and renames it into place, all or nothing;
  - drops `__MACOSX/`, `._*` and `.DS_Store` entries (see open question 6).
- **Failing tests first** (`ProjectZipExtractorTests`):
  - Fixtures are built by a test-only `HostileZip` builder that hand-writes local headers and the central directory. `ZipWriter` refuses bad names, so it can't make them.
  - Cases: traversal (`../x`, `/abs`, `a/../../x`); symlink mode; encrypted flag; too many entries (cap injected at 10); a bomb (cap injected at 64 KB, 1 MB of deflated zeros); a declared size smaller than the inflated size; over the compressed cap; duplicate names.
  - Each case asserts the destination does not exist afterwards. One case asserts a valid zip extracts byte-for-byte.

### 3. Import tree and pure mapper (lane: 3a → 3b → 3c → 3d; same files, so run in order)
**Shared types** (`Import/ImportTree.swift`, `ImportPlan.swift`, `ImportReport.swift`, `ImportMapper.swift`):
- `ImportTree`:
  - `files: [File(path, size)]`;
  - an injected `read: (String) throws -> Data`;
  - `ImportTree.memory([path: Data])` for tests;
  - `ImportTree.scan(directory:)` for real directories. `scan` refuses symlinks and is tested in 3a.
- `ImportMapper.map(_ tree: ImportTree, context: ImportContext) -> Result<(ImportPlan, ImportReport), ImportError>`:
  - `ImportContext` carries the suggested name and an optional `origin`.
  - The mapper makes no file-system or network calls.

**3a. Share Source shape** (depends on 1)
- Detection: `project.json` at the root, or inside the single top-level folder.
- Mapping:
  - sources follow `fileOrder`; any `.swift` file not listed is appended in sorted order;
  - `Assets/**` maps one to one;
  - `Packages.resolved` and `notes.md` are carried as raw bytes;
  - every manifest field is copied.
- Names that fail `ProjectStore.validateFileName` or `AssetPath.validate` go through the 3b/3c sanitizer and are reported. Even a hostile `project.json` cannot write outside the project.
- **Tests:** v1 tree, v2 tree, a v2 tree with an invalid file name (reported, and the report is not clean), a clean tree (`report.isClean`).

**3b. Best-effort sources and entry point**
- **Inclusion:**
  - Include every `.swift` file except `Package.swift` and files under the excluded folders the spec lists.
  - Flatten to the top level.
  - Handle collisions case-insensitively over sorted paths: the first claimant keeps the name; later ones get a `Parent_` prefix, then a numeric suffix if they still collide.
  - Sanitize invalid names. Report every rename.
- **Entry point:**
  - Count files that contain an `@main` attribute (line-anchored, outside `//` comments), plus files named `main.swift`.
  - Zero gives "no app entry point". More than one gives a conflict warning.
- Skipped files are counted by kind (`SkipKind`: xcassets, storyboard/xib, Info.plist, entitlements, ObjC/C/C++/header, other).
- An import with no Swift files fails with `ImportError.noSwiftSources`.
- **Naming:** the subdir, else the repo, else the zip folder. The fresh project gets the default icon and the blank template's metadata.
- **Tests:**
  - a SwiftPM repo with `Sources/`, `Tests/` and a nested `Row.swift` collision (`Views_Row.swift`, then a numeric suffix);
  - an Xcode repo with `.xcodeproj`, storyboards and `Info.plist`;
  - zero `@main` and two `@main`;
  - an empty repo;
  - a repo with only `Package.swift`.

**3c. Assets**
- An `AssetKind` file outside the excluded folders becomes an asset.
- Under `Resources/` or `Assets/`, the file keeps its relative path if `AssetPath.validate` passes (4 levels at most). Otherwise it moves to the top of `Assets/` with a collision-safe name, and that is reported.
- A file whose `MagicBytes` don't match its extension is skipped and reported.
- Files over 10 MB are skipped. Files past the 50 MB total are skipped, taken in sorted path order. Use the `AssetLimits` constants.
- **Tests:** nested `Resources/` kept as is; a file 5 levels deep flattened and reported; an oversize file; the quota cut-off in path order; a magic-byte mismatch.

**3d. Packages (still pure)**
- Look for SwiftPM `Package.resolved` (pin format v1, v2 and v3) at the root, in `*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/`, and in `*.xcworkspace/xcshareddata/swiftpm/`.
- GitHub pins that have a version become `PackageRequest(url, version)` with an exact requirement. Check which `exact:`/`from:` syntaxes `PackageManager.add` accepts.
- Pins with only a branch or revision are reported.
- Otherwise, parse `Package.swift` with `ManifestParser`/`ManifestInterpreter`. Non-GitHub dependencies and parse failures are reported.
- **Tests:** v2 pins from inside an `.xcodeproj`; a manifest-only repo; a non-GitHub dependency; an unparseable manifest; a branch pin.

### 4. Staging and new-project commit (depends on 1, 3a)
- **Files:** `Import/ProjectImporter.swift`, plus a small `ProjectStore` API:
  - `adoptStaged(at:project:)`, which moves the staged folder into `root/<id>` and calls `didChangeProjects`;
  - `project(withBundleID:)`.
- **Staging:**
  - Stage in `<root>/../ProjectImports/<uuid>/`. That is outside `root`, so `list()` never sees a half-written project, and on the same volume, so the final step is a rename.
  - Write sources, assets, notes, `Packages.resolved` and `project.json`.
  - Leftover staging folders are purged when the importer is created.
- **Bundle ID:** keep the manifest's ID if it is valid (open question 2) and no local project uses it. A local match gives `.collision(existing)`. Otherwise mint a fresh ID.
- **Failing tests first** (`ProjectImporterTests`, through a real `ProjectStore` on a temp root):
  - a new import creates the project and preserves the bundle ID;
  - a collision is detected;
  - a failure injected mid-stage (an unreadable tree entry) leaves no project and no staging folder;
  - `discard` removes the staging folder.

### 5. Checkpoints cover notes and settings (independent; **review.concurrency**, since this is data integrity)
- **File:** `Agent/AgentSnapshotStore.swift`.
- `take`/`takeNext` gain `includesSettings: Bool = false`. When it is true, they also copy `agent/notes.md` and write a `settings.json` holding `build` and `allowedDomains`.
- `restore` applies those only when the checkpoint has them. The `.beforeRestore` checkpoint it takes first gets `includesSettings` whenever the target has it, so the undo can itself be undone.
- `diffCount` counts the notes file and the settings.
- **Failing tests first:**
  - restoring a settings checkpoint reverts the notes, `build` and `allowedDomains`;
  - restoring an older checkpoint without settings leaves them untouched;
  - restoring and then restoring the `.beforeRestore` checkpoint gets the imported state back.

### 6. Replace and Import as Copy (depends on 4, 5)
- **`commitReplace(staged, into: id)`:**
  1. `takeNext(kind: .manual, label: "Before import", includesSettings: true)`.
  2. `replaceSources`.
  3. Swap `Assets/`: rename the old folder aside, move the new one in, delete the old one.
  4. Write or remove `Packages.resolved`; write the notes.
  5. Apply the settings with `setBuildSettings` and a new `setAllowedDomains`.
  6. Keep the id, the bundle ID, `agent/` (chats) and the checkpoints.
  - Any failure after step 1 restores that checkpoint and rethrows.
- **`commitCopy`** is the same as `commitNew` with a fresh ID. Neither path touches the existing project.
- **Tests** (`ProjectImportReplaceTests`):
  - Replace keeps the chat threads file and the bundle ID;
  - undo through `restore(id:)` returns the original sources, assets, resolved file, notes and settings exactly;
  - Copy leaves the original byte-identical, with a new ID;
  - a failure injected in step 3 restores the original.

### 7. GitHub input parser (independent, pure)
- **File:** `Import/GitHubImportInput.swift`.
- It accepts `owner/repo`, `github.com/owner/repo`, `https://www.github.com/owner/repo.git`, a trailing slash and `…/tree/<segments…>`.
- It returns `owner`, `repo` and `treeSegments: [String]`. Ref and subdir are split later, in step 9.
- It rejects other hosts, `..` segments, empty or invalid owner/repo characters, and URLs that carry a query or fragment.
- **Tests:** parameterized over every input form, including `tree/feature/x/App`, plus the rejection cases.

### 8. Token header policy (independent; send to **review.security**)
- **Files:** `Assets/AssetDownloader.swift` (`AssetFetching`/`GuardedHops`), `Assets/GuardedFetch.swift`, the URLSession fetcher, and new `Import/GitHubAuth.swift`.
- Add `headers: @Sendable (URL) -> [String: String]`, defaulting to empty. `GuardedHops.follow` evaluates it per hop and passes the result to `fetcher.get(_:maxBytes:headers:)`; existing fetchers get a default that ignores headers.
- `GitHubAuth.headers(token:)` returns `Authorization: Bearer` only when the scheme is `https`, the lowercased host is exactly `api.github.com` and there is no explicit non-443 port. It always returns `Accept` and `X-GitHub-Api-Version`.
- **Failing tests first** (`GitHubAuthHeaderTests`, `URLProtocol` stub over the real URLSession fetcher):
  - api.github.com redirects with a 302 to a codeload host: the first request carries `Authorization` and the second doesn't;
  - `http://api.github.com`, `api.github.com.evil.com` and `api.github.com:8443` get no token;
  - URLSession's automatic redirect-following stays off, so the stub sees two requests.

### 9. GitHub repo source (depends on 7, 8)
- **File:** `Import/GitHubRepoSource.swift`.
- **Default branch:** with no tree segments, read `default_branch` from `GET /repos/{o}/{r}`, size-capped.
- **Ref to SHA:** for k = 1…min(n, 10), request `GET /repos/{o}/{r}/commits/{segments[0..<k]}` (each component percent-encoded) with `Accept: application/vnd.github.sha`. The first 200 wins, and the remaining segments become the subdir. Any non-404 error stops the search.
- **Tarball:** no token → `codeload…/tar.gz/{sha}`; with a token → `api.github.com/repos/{o}/{r}/tarball/{sha}`. Unpack with `PackageArchive.extract`.
- **Subdir:** if the subdir doesn't exist, that is `.subdirNotFound`. Return the tree root and `ProjectOrigin`.
- **Errors:**
  - 404 without a token → "not found, or private — add a GitHub token"; 404 with a token → not found;
  - 401 → invalid token;
  - 403 or 429 → rate-limited, wait or add a token. This matches the existing mapping in `GitHubPackageSource`.
- **Tests** (fake `AssetFetching`; tarball fixture built with the existing Packages test tar helper, or a new small one):
  - default branch;
  - the slashed branch `feature/x` plus subdir `App`;
  - each error;
  - a missing subdir;
  - the token path uses the api.github.com tarball URL.

### 10. Package resolution at commit time (depends on 3d, 4)
- In staging, the importer runs `PackageManager(projectDirectory: staging, …)` and calls `add` for each `PackageRequest`, using the anonymous `GitHubPackageSource`. The token is out of scope for package fetches.
- A failure adds a report warning and the import continues (open question 4).
- **Tests:** a fake `PackageSource` that succeeds for one request and fails for another; the result has one pin and one warning.

### 11. Import model (depends on 2, 4, 6, 9, 10)
- **File:** `Import/ProjectImportModel.swift`, `@Observable`.
- States: idle → fetching → mapping → needsChoice(existing) → committing → finished(project, report?) / failed(message).
- A zip URL is opened under security-scoped access, following the pattern in `SDKSetupModel:236`. Cancelling cleans up the temp and staging folders.
- `report` is set only when it is not clean.
- `ImportReport.plainText` is the text the **Copy** button puts on the pasteboard.
- **Tests:** zip happy path; collision, then Replace/Copy/Cancel; cancel during fetch leaves nothing behind; a clean Share Source import gives no report; `plainText` contents.

### 12. GitHub token storage and Settings row (independent)
- Add `KeychainKeyStore.gitHub` (service `studio.blackpaw.appwright.github`, account `token`).
- Add a GitHub row to `SettingsRootView` that opens a paste/replace/remove screen with the token masked. Reuse `KeyScreen` if it isn't tied to providers.
- No logic tests here; this is wiring. Verify with a simulator screenshot.

### 13. UI (depends on 11, 12; TDD exception for UI styling, verified by screenshots)
- **Project list:** the toolbar **+** becomes a `Menu` with New Project, Import Zip… and Import from GitHub…. Keep "New with Agent" as it is. The empty state gets the two import buttons.
- **Zip import:** `.fileImporter([.zip])`.
- **New views:**
  - `GitHubImportSheet` (field, progress, cancel, errors);
  - a collision `.alert` with Replace "<name>" (destructive), Import as Copy and Cancel;
  - `ImportReportSheet` with counts, renames, skips and warnings, plus **Copy** and **Done**.
- **Verify:** `scripts/sim-*.sh` screenshots of the menu, the sheet, the alert and the report. Check each one against the HIG before it is posted.

### 14. Round-trip test (depends on 1, 2, 3a, 4)
- Export with `SourceArchive.write`, then run the extractor, the mapper and the commit.
- Every `Project` field, file, asset, `Packages.resolved` and the notes must be equal, except `id`, chats and history.

### 15. Integration gate
- Full suite under `heavy`, in the background.
- Simulator build.
- Live smoke: `APPWRIGHT_LIVE_IMPORT=1 swift test --filter ImportLiveSmoke`, run once against a small public repo. The test is skipped unless the env var is set.
- Device IPA: `build-device-ipa.sh` without an outer `heavy`. It goes into the end-of-batch device retest list.

## Parallel lanes
- **Start together:** 1, 2, 5, 7, 8 and 12.
- **Mapper lane:** 3a (after 1), then 3b, 3c, 3d.
- **Then:** 4 after 1 and 3a; 9 after 7 and 8; 6 after 4 and 5; 10 after 3d and 4; 14 after 1, 2, 3a and 4.
- **Last:** 11, then 13, then 15.

## Review routing
- **review.security:** step 2 (zip extractor), steps 8 and 9 (token header and redirect policy, input parsing), and the staging path handling in step 4.
- **review.concurrency:** steps 5 and 6 (checkpoint coverage, Replace and rollback).
- **review:** everything else.

## Risks
- **Hostile archives.** Hostile Share Source manifests or repos could write outside the project. Mitigation: every name passes through the existing validators or the sanitizer, and every write goes under the staging root.
- **Lying zip sizes.** A zip's declared sizes may not match its contents. Mitigation: the running extracted-bytes cap, plus `ZipReader`'s check that output stays within the declared size.
- **Header leaks.** A URLSession that follows redirects on its own would bypass the per-hop policy. Mitigation: the test in step 8 asserts the stub sees two separate requests.
- **Rate limits.** Anonymous GitHub API calls are capped at 60 per hour. The slashed-ref search costs up to 10 calls and package resolution adds more, so a large repo can hit the limit. The errors point users to adding a token.
- **Concurrent Replace.** Replacing a project whose agent is mid-request, or which is open in the editor, could race with the agent's writes (open question 5).
- **Changing `AssetFetching`.** Adding headers to the protocol touches every conformer, including the asset downloader and its tests. This is a mechanical change, but the review must check it.
- **Noisy reports.** Docs folders full of images (README screenshots) would be imported as top-level assets and reported (open question 7).

## Open questions (the spec doesn't settle these)
1. **Replace: name, display name and icon.** The spec lists sources, assets, packages, notes and "settings". Recommendation: keep the existing project's name, display name and icon, and treat "settings" as `build` plus `allowedDomains`.
2. **Accepting an imported bundle ID.** Recommendation: keep it only if it matches `studio.blackpaw.guest.p<8 lowercase hex>`, the pattern `OrphanSweep` relies on. Otherwise mint a fresh ID and say so in the report.
3. **Which checkpoints carry notes and settings.** Recommendation: only the Before-import checkpoint. Capturing them in every checkpoint would change what agent Undo does today.
4. **Packages that fail to resolve during a best-effort import.** Recommendation: warn in the report and import without them.
5. **Pins in SwiftPM `Package.resolved`.** Recommendation: when `Package.swift` parses, adopt only its direct dependencies, at the pinned versions; when it doesn't, adopt every GitHub pin.
6. **Replace while the target's agent is running, or the project is open.** Recommendation: refuse with "Stop the agent first". Where that busy state is tracked still needs to be located during step 11.
7. **macOS metadata in zips.** `__MACOSX/`, `._*` and `.DS_Store` entries from Finder-made zips would otherwise break single-folder detection. Recommendation: drop them silently.
8. **Image files outside `Resources/` and `Assets/`.** For example `docs/*.png`. Recommendation: follow the spec, import them at the top of `Assets/`, and report them by count.
9. **Live smoke repo.** Which small public repo to use, chosen at the gate.

## Resolutions (orchestrator, 2026-12-11)
All open questions 1–8 resolved as recommended above:
1. Replace keeps the existing name, display name and icon. "Settings" means `build` + `allowedDomains`.
2. An imported bundle ID is kept only if it matches `studio.blackpaw.guest.p<8 hex>`. Otherwise a fresh ID is minted and the report says so.
3. Only the "Before import" checkpoint includes notes and settings.
4. Packages that fail to resolve produce a report warning, and the import continues without them.
5. If `Package.swift` parses, only its direct dependencies are imported, at their pinned versions. Otherwise all GitHub pins are imported.
6. Replace is refused while the target project's agent is running.
7. `__MACOSX/`, `._*` and `.DS_Store` are dropped silently.
8. Images outside `Resources/` and `Assets/` are imported at the top level and reported by count.

Q9 (which repo the live smoke test uses) is decided at the merge gate.
