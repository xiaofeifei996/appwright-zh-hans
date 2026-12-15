# Project import

Owner: Evan. Created 2026-12-11. Decisions so far:
- **Repos:** import any Swift repo on a best-effort basis and show an import report. Zip import and GitHub import share one pipeline.
- **Round-trip:** extend the Share Source manifest. Import keeps the exported bundle ID.
- **Bundle-ID collision:** ask each time. **Replace** takes a checkpoint first and keeps the project's chats; **Import as copy** gets a fresh ID.
- **GitHub:** a URL or `owner/repo`, with an optional ref and subdir. Public repos work with no token; an optional token in the keychain unlocks private repos.

## Goal
Bring a project into Appwright from a `.zip` or from a GitHub repo. A Share Source export comes back exactly as it was, minus chats and history. Any other Swift repo becomes a runnable-as-possible project, plus a report on what didn't fit.

## Today
- Share Source (`Support/Zip/SourceArchive.swift`) zips `<name>/` containing:
  - the flat `.swift` files;
  - `Assets/**`;
  - `Package.resolved`;
  - the agent notes;
  - `project.json` (`SharedProjectManifest`: name, icon and template only).
- A project is a flat set of `.swift` files (`ProjectStore.validateFileName`) plus `Assets/`. Assets can nest at most 4 levels (`AssetPath`), with at most 10 MB per file and 50 MB per project, and the allowed types are those in `AssetKind`. The project also has `Package.resolved` and its `Project` and `BuildSettings` metadata.
- `GitHubPackageSource` fetches public tarballs anonymously from codeload. `PackageArchive` unpacks tar.gz safely: it rejects traversal, requires a single top-level folder, and caps at 25 MB compressed, 150 MB extracted and 10k entries.
- `ZipReader` exists for SDK slices only. It has no general-purpose limits for extraction.
- Nothing imports projects today. New projects come only from `NewProjectSheet` templates.

## Design

### 1. Entry points
The project list's toolbar **+** becomes a menu with three items: **New Project**, **Import Zip…** (`fileImporter`, `.zip`) and **Import from GitHub…**. The empty state gets the same two import actions.

### 2. Sources produce a file tree
Both sources produce a temporary extracted directory that the importer maps into a project.
- **Zip.** A new guarded zip extractor:
  - rejects absolute paths, `..`, NUL, symlinks (external attributes) and encrypted entries;
  - caps at 10k entries and 150 MB extracted, which is enforced while inflating, not from declared sizes, and 25 MB compressed;
  - returns a typed error naming the offending entry.
- **GitHub.**
  - **Input.** One field accepts `owner/repo`, `github.com/owner/repo[.git]`, or `…/tree/<ref>/<subdir>`. Branch names that contain `/` must resolve correctly. Without a ref, the default branch is used.
  - **Ref to SHA.** The ref is resolved to a commit SHA via the API. The tarball for that SHA is fetched and unpacked with `PackageArchive` and its existing limits.
  - **Without a token:** the anonymous API and codeload, as packages use today.
  - **With a token:** `api.github.com/repos/{o}/{r}/tarball/{sha}`, which redirects to a signed codeload URL.
  - **Token handling.** The `Authorization` header is sent only to `api.github.com` over HTTPS and is never forwarded on a redirect to another host.
  - **Errors.**
    - 404 without a token says "not found, or private — add a GitHub token".
    - 401 says the token is invalid.
    - Rate-limiting says to wait or add a token.
  - **Subdir.** When given, the subdir becomes the import root. If it doesn't exist, that's an error.
- **Token setting.** Settings gets a **GitHub** row where you paste, replace or remove a personal access token. The token is stored in the keychain and shown masked. In this scope it is used only for import.

### 3. Mapping (pure: tree → `ImportPlan` + `ImportReport`)
The mapping is a pure function, so it can be tested without I/O.
- **Share Source shape.** The root, or its single top folder, contains `project.json`.
  - Import is lossless: sources in `fileOrder`, assets, `Package.resolved`, agent notes and every manifest field.
  - Manifests without a version (v1) import, with defaults for the missing fields.
- **Best-effort shape.** Anything else.
  - **Sources.** Every `.swift` file under the root goes in, except `Package.swift` and anything under `Tests/`, `*Tests/`, `.build/`, `.git/`, `Pods/`, `Carthage/`, `DerivedData/`, `*.xcodeproj/`, `*.xcworkspace/` or `*.playground/`. Files are flattened to the top level.
  - **Name collisions.** Names are compared case-insensitively. A colliding file is prefixed with its parent folder (`Views_Row.swift`). If it still collides, it gets a numeric suffix. Names that fail `validateFileName` are sanitized. Every rename is reported.
  - **Assets.**
    - A file of an `AssetKind` type that is not in an excluded folder becomes an asset.
    - Files under a `Resources/` or `Assets/` folder keep their path relative to that folder, provided it is at most 4 levels deep and every name is valid. Otherwise the file goes to the top of `Assets/` with a collision-safe name, and that is reported.
    - Files over 10 MB are skipped and reported.
    - Asset files beyond the 50 MB project total are skipped and reported, taken in path order.
  - **Packages.**
    - The first source of pins is a `Package.resolved` at the root or inside `*.xcodeproj` / `*.xcworkspace`; its GitHub pins are adopted.
    - Otherwise, the dependencies in `Package.swift` are parsed (`ManifestParser`) and resolved with the existing resolver.
    - Non-GitHub dependencies, and manifests that fail to parse, are reported.
  - **Skipped and reported:** `.xcassets`, storyboards and XIBs, `Info.plist`, entitlements, ObjC/C/C++ files and headers, and other unsupported files. The report counts these by kind rather than listing each file.
  - **Entry point.** `@main` and `main.swift` are counted.
    - Zero gives the warning "no app entry point".
    - More than one gives a conflict warning.
    - Either way, the import still proceeds.
  - **Name.** The project is named after the subdir, else the repo, else the zip's folder. It gets a fresh bundle ID, the default icon and the blank template's metadata, but no template files.
- **Failure.** No `.swift` files after mapping means import fails with "No Swift sources found". Nothing is created.

### 4. Manifest v2 (export side)
`project.json` gains `formatVersion: 2` and these optional fields:
- `displayName`
- `bundleID` (the base ID, without the SideStore team suffix)
- `build` (`BuildSettings`)
- `allowedDomains`
- `fileOrder`
- `assetOrder`
- `origin` (`{repo, ref, sha, subdir}`; present only for projects imported from GitHub)

Decoding tolerates unknown fields. Older Appwright builds that read a v2 manifest keep working, because the new fields are additive.

### 5. Commit
- **Bundle ID.** The bundle ID is kept when the manifest has one and no local project uses it. Otherwise the project gets a fresh ID.
- **Collision.** If a local project already has that bundle ID, an alert asks:
  - **Replace "<name>"** takes a checkpoint of the existing project, then swaps in the sources, assets, `Package.resolved`, notes and settings. Its chats are kept. Undo goes through the existing checkpoint restore. If checkpoints don't cover assets or settings today, this work extends them.
  - **Import as Copy** creates a new project with a fresh ID.
  - **Cancel.**
- **Atomicity.** The project is built in a staging directory and moved into place only when mapping and validation succeed. A failure or cancel leaves no partial project behind.
- **GitHub origin.** GitHub imports record `origin` on the `Project`.

### 6. Report
After any import that skipped, renamed or warned about something, a sheet shows:
- imported counts;
- renames;
- skips with reasons;
- warnings, such as the entry point or packages.

The sheet has **Copy** and **Done**. A clean Share Source import shows no report.

## Out of scope
"Update from GitHub" (re-sync from `origin`), using the token for package fetches, registering a document type or "Open in Appwright", `.xcassets` conversion, git history, and importing chats.

## Testing
- **Mapper unit tests** cover the hostile and typical trees:
  - a Share Source v1 tree and a v2 tree;
  - a SwiftPM repo with `Sources/`, `Tests/` and a nested collision;
  - an Xcode repo with `.xcodeproj`, assets and storyboards;
  - zero and multiple `@main`;
  - over-limit assets;
  - an empty repo.
- **URL parser** tests cover every input form, including a slashed branch.
- **Zip extractor** tests use hostile fixtures: traversal, a symlink, a bomb, too many entries and an encrypted entry.
- **Token header policy** is tested at the `URLProtocol` boundary, including the redirect to another host.
- **Collision, replace and undo** are tested through `ProjectStore`.
- **Round trip:** export, import, then check field-by-field equality, except chats and history.
- A live smoke against a small public repo runs once, at the merge gate.
