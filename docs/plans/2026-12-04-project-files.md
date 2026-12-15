# Plan: project files (assets the agent can write or download)

Spec (source of truth): `docs/specs/2026-12-04-project-files.md`. Save this plan as `docs/plans/2026-12-04-project-files.md`.
Paths: `ERK = host/EditRunKit/Sources/EditRunKit`, `ERKT = host/EditRunKit/Tests/EditRunKitTests`. Unit tests: `cd host/EditRunKit && swift test --filter '<Regex>'`.

## Findings that shape the design
1. **Nothing skips compilation today.** `BuildPipeline.run` (`host/Sources/BuildService.swift:122-243`) always snapshots, compiles, links and packages. There is no source fingerprint. `BuildPipeline` has no test seam and the app has no unit-test target. So the reuse decision and the source digest go in EditRunKit as pure code. The host only wires them in.
2. **`GuestPackager` is untested and lives in the app** (`host/Sources/GuestPackager.swift:46`, `package(executable:spec:into:)` `:54`). It copies only the executable and a generated `Info.plist`. It is pure `FileManager` code, so step 6 moves it into `ERK/Build/` (a mechanical move) and tests it there.
3. **Signing happens in two places.** The linker signs the binary ad hoc (`ERK/BuildArgs.swift:48`). `GuestInstaller.install` (`ERK/Runtime/GuestInstaller.swift:40-55`) copies the whole `.app` and writes a fresh `LCAppInfo.plist` with no `LCPatchRevision`, so LiveContainer patches and re-signs on every install. Reusing the executable and reinstalling therefore covers "repackage and re-sign" with no new signing code. Assets come along because the installer copies the whole bundle.
4. **The docs fetcher can't carry downloads.** `DocsFetching.fetch(_:) -> (status, data)` (`ERK/Agent/Docs/AppleDocsLookup.swift:3-5`) buffers whole JSON pages, follows only developer.apple.com redirects and does no DNS check. Downloads get their own per-hop streaming protocol. The policy (guards, redirects, caps, magic bytes, timeout) lives in a testable `AssetDownloader`, and the URLSession adapter stays thin. It reuses `URLSessionTransport.makeConfiguration()` and the streaming pattern of `URLSessionDocsFetcher` (`:65-126`).
5. **The tool and record patterns to reuse:**
   - tools are declared in `AgentTools.definitions` (`ERK/Agent/AgentTools.swift:45-74`), validated by `ToolValidator.validate` (`:110-171`) and executed by `ProjectToolExecutor.run` (`ProjectToolExecutor.swift:54-88`), which returns `ToolOutcome(text:isError:effect:)`;
   - network tools are runner-handled through an injected dependency, like `appleDocs` (`AgentRunner.swift:658`), with caps in `AgentRunner.Caps` (`:36-50`) and cap errors returned as `isError` tool results (`:161`, `:662`);
   - record fields are optional and decode as nil (`AgentRunRecord.swift:27-34`, `Progress` `decodeIfPresent` `:106-110`).
6. **The existing tools have no caps.** There is no tool-call cap, so "downloads count as tool calls" means each download is one ordinary tool call within the turn budget (`maxTurns`), and no new tool-call cap is added. `read_file` has no size cap; the 64 KB cap applies to text assets only.
7. **Names can't collide with bundle files.** Every allowed extension differs from `.swift`, `.plist` and the extensionless executable, so assets at the `.app` root can't overwrite the executable, `Info.plist` or `_CodeSignature`. The Swift-name clash check is still enforced through one shared validator, which costs nothing. iOS APFS is case-sensitive, so case-insensitive uniqueness has to be enforced in code.
8. **The scripted e2e fakes the network at the protocol level.** `AgentE2E.swift:177` defines `StubDocsFetcher: DocsFetching`, and `Script.steps` is at `:264`. The tiny-image fixture comes from a stub `AssetFetching` and a stub resolver in the same file. `DocsProbe.swift:28` and `scripts/sim-docs-probe.sh` are the pattern for the real-network smoke with no Claude call.

## Step 1: asset name rules and model (EditRunKit, pure)
- New `ERK/Assets/AssetName.swift`:
  - `AssetName.validate(_ name: String, existingAssets: [String], swiftFiles: [String]) -> Result<String, ToolInputError>`;
  - the regex `^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$`;
  - the extension is lowercased and checked against `AssetKind.allowed`;
  - case-insensitive uniqueness against existing assets (overwriting the same name, compared case-insensitively, is allowed and reported as an overwrite) and against Swift file names.
- `AssetKind`: `image | text | audio | video | font | pdf | model`, with `isText` (txt, json, csv, md) and `isImage`.
- `ProjectAsset {name, bytes, kind}`.
- Failing tests (`ERKT/Assets/AssetNameTests.swift`):
  - accepted: `photo.jpg`, `_a.b-c.JSON` (uppercase extension), a name 64 characters long;
  - rejected: `../x.png`, `a/b.png`, `.hidden.png`, `-x.png`, a name 65 characters long, `x.swift`, `x.exe`, `x` with no extension, `Photo.PNG` when `photo.png` exists (as a new asset), a control character, an empty name.
- Verify: `swift test --filter AssetNameTests`

## Step 2: Project and ProjectStore assets
- `Project` (`ERK/Project.swift:4`) gains `assetOrder: [String]`, read with `decodeIfPresent` and defaulting to `[]`, the same way `icon` is (`:27-36`).
- Assets live in `<project>/Assets/`. The disk is the source of truth, and `load(_:)` reconciles `assetOrder` with it, as it already does for `fileOrder` (`:68-78`).
- `ProjectStore` gains `assetStore(for: projectID) -> ProjectAssetStore`.
- New `ERK/Assets/ProjectAssetStore.swift` (struct, directory and `FileManager` injected) with:
  - `list() -> [ProjectAsset]`;
  - `totalBytes()`;
  - `write(name:data:)` (atomic);
  - `delete(name:)`;
  - `read(name:limit:)`;
  - `makeTempFile() -> URL` under `<project>/.tmp/` (same volume, so the commit is an atomic move);
  - `commit(temp:as:)`;
  - `purgeTemp()`, called from `load`.
- `snapshotSources` and Swift listing stay as they are. `swiftFiles(in:)` already ignores directories.
- Failing tests (`ERKT/Assets/ProjectAssetStoreTests.swift`, `ProjectStoreTests`):
  - a `project.json` without `assetOrder` decodes with no assets;
  - one with `assetOrder` round-trips;
  - write, then list returns sizes;
  - delete removes the file and the order entry;
  - a leftover `.tmp/x` is purged on load;
  - a file dropped into `Assets/` out of band appears after load;
  - Swift file listing is unchanged by an `Assets/` folder.
- Verify: `swift test --filter 'ProjectAssetStore|ProjectStore'`

## Step 3: write_asset and the existing tools on assets
- `ToolCall` gains `.writeAsset(name:contents:encoding:)` and `.downloadAsset(url:name:)`.
- `AgentTools.definitions` gains both tools. `encoding` is a string checked against `text|base64` in `ToolValidator`, with a model-facing message.
- `ProjectToolExecutor.run`:
  - **`writeAsset`:** validate the name (step 1); decode base64 strictly (reject on failure with "contents isn't valid base64"); cap at 1 MiB after decoding ("Asset is N bytes; write_asset accepts up to 1 MB per call"); enforce the 50 MiB project total, excluding the bytes of the asset being overwritten (see open question 2); write; return "Wrote data.json (4 KB)." with effect `.wroteAsset(name:bytes:)`.
  - **`listFiles`:** the existing Swift list, then an `Assets:` block of `- name (size)` lines, or "(no assets)".
  - **`readFile`:**
    - a text asset returns its UTF-8 text, truncated at 64 KiB with `[Truncated: showing 64 KB of N]`;
    - a binary asset returns an error naming its kind and size;
    - invalid UTF-8 is an error.
  - **`deleteFile`:** the name resolves to a Swift file or an asset; effect `.deletedAsset(name:)`.
  - **`downloadAsset`:** returns the runner-handled stub, like `appleDocs`.
- `ERK/Assets/AssetSize.swift`: `label(bytes) -> String`. It is deterministic and fixed: B under 1 KB, whole KB, MB with one decimal. It is used by tools, log rows and the UI, so tests don't depend on `ByteCountFormatter` locale output.
- Failing tests (`ERKT/Agent/ProjectToolExecutorAssetTests.swift`, `ToolValidatorTests`, `AssetSizeTests`):
  - text and base64 writes produce identical bytes;
  - 1 MiB + 1 byte is rejected and leaves no file;
  - bad base64 is rejected;
  - an `encoding` of `hex` is a validation error;
  - an overwrite replaces the content;
  - `list_files` shows both sections;
  - `read_file` on a 70 KB `.csv` truncates with the note;
  - `read_file` on a `.png` is an error;
  - `delete_file` on an asset removes it;
  - `write_file` with `x.json` is still rejected (the Swift-only rule is unchanged).
- Verify: `swift test --filter 'ProjectToolExecutorAsset|ToolValidator|AssetSize'`

## Step 4: URL guard and magic bytes (pure)
- New `ERK/Assets/AssetURLGuard.swift`:
  - `protocol HostResolving: Sendable { func resolve(_ host: String) async throws -> [IPAddress] }`;
  - `AssetURLGuard.check(_ url: URL, resolver:) async -> Result<URL, AssetDownloadError>`.
- The guard rejects:
  - any scheme other than https;
  - userinfo in the URL;
  - an empty host;
  - `localhost` and `*.localhost`;
  - `*.local`;
  - IP literals in a blocked range;
  - hostnames that resolve to any blocked address (all addresses checked);
  - hostnames that resolve to nothing.
- IP literals are parsed with `inet_aton` semantics, so `2130706433`, `0x7f.1` and `127.1` count as literals. Bracketed IPv6 literals are parsed too.
- Blocked ranges, a single named constant:
  - IPv4: `0/8`, `10/8`, `100.64/10`, `127/8`, `169.254/16`, `172.16/12`, `192.168/16`, `224/4`, `240/4`;
  - IPv6: `::`, `::1`, `fc00::/7`, `fe80::/10`, `ff00::/8`, and IPv4-mapped `::ffff:0:0/96` and NAT64 `64:ff9b::/96` (their embedded IPv4 address is re-checked).
- `SystemHostResolver` uses `getaddrinfo` in a detached task. It isn't unit-tested; the smoke in step 11 covers it.
- New `ERK/Assets/MagicBytes.swift`: `matches(kind/extension, prefix: Data) -> Bool`:
  - png `89 50 4E 47`; jpg/jpeg `FF D8 FF`; gif `GIF8`;
  - webp `RIFF....WEBP`; wav `RIFF....WAVE`;
  - heic: `ftyp` at offset 4 with brand heic/heix/mif1/msf1/hevc;
  - mp4/m4a/mov: `ftyp` at offset 4 (mov also accepts `moov`/`mdat`/`wide`/`free`);
  - mp3: `ID3`, or a frame sync `FF Ex`/`FF Fx`;
  - caf `caff`; pdf `%PDF`.
  - Text, font and mlmodel files are unchecked, per the spec.
- Failing tests (`AssetURLGuardTests`, with a fake resolver; `MagicBytesTests`):
  - `http://`, `https://localhost/`, `https://printer.local/`, `https://10.1.2.3/`, `https://[::1]/`, `https://[::ffff:192.168.0.1]/`, `https://2130706433/` and `https://user:pw@example.com/` are rejected;
  - `example.com` resolving to `192.168.1.5` is rejected;
  - a host resolving to one public and one private address is rejected;
  - `upload.wikimedia.org` resolving to a public address passes;
  - one valid and one invalid prefix per checked extension.
- Verify: `swift test --filter 'AssetURLGuard|MagicBytes'`

## Step 5: AssetDownloader with a fake fetcher (pure policy)
- `protocol AssetFetching: Sendable { func get(_ url: URL) async throws -> AssetHop }`. `AssetHop` is either `.redirect(status, location: String)` or `.body(status, contentLength: Int?, chunks: AsyncThrowingStream<Data, Error>, remoteAddress: () -> IPAddress?)`. The fetcher never follows redirects itself.
- `AssetDownloader(fetcher:, resolver:, timeout: Duration = .seconds(60), sleep: @Sendable (Duration) async throws -> Void)`, method `download(url:name:into: ProjectAssetStore) async -> AssetDownloadResult`, either `.downloaded(name, bytes, host)` or `.failed(message)`:
  1. Validate the name. Check the URL with the guard.
  2. Fetch a hop. On a redirect, resolve the location relative to the current URL, re-check it, and allow at most 3.
  3. Accept only status 200.
  4. Reject early when `contentLength` exceeds the limit, where limit = min(10 MiB, 50 MiB − (project total − bytes of an asset being overwritten)).
  5. Stream the chunks into `makeTempFile()`, aborting when the running total passes the limit.
  6. After the stream ends, check that `remoteAddress()` is not blocked, as a DNS-rebinding backstop.
  7. Check the magic bytes on the first 16 bytes.
  8. Commit.
  9. Any failure, cancellation or timeout removes the temp file (`defer`).
- The whole operation races `sleep(timeout)` in a task group. Tests inject a `sleep` that throws immediately or never returns, so there are no real waits.
- Error texts name the reason without echoing response bodies. Examples: "Download blocked: example.com resolves to a private address.", "photo.jpg is over 10 MB.", "The project's assets would pass 50 MB.", "photo.jpg doesn't look like a JPEG."
- Failing tests (`ERKT/Assets/AssetDownloaderTests.swift`, a fake fetcher that yields scripted chunks, a fake resolver, and a temp project):
  - success writes the exact bytes and reports the host;
  - a redirect to `https://127.0.0.1/` is rejected after the hop;
  - a 4th redirect is rejected;
  - a relative redirect is resolved and checked;
  - a 10 MiB + 1 byte stream aborts with no file in `Assets/` or `.tmp/`;
  - a project at 45 MiB plus a 6 MiB stream aborts with nothing left behind;
  - a declared `contentLength` over the limit aborts before reading;
  - a JPEG name with PNG bytes is a mismatch, leaving no file;
  - a 404 fails;
  - a fetcher that throws midway leaves no file;
  - a timeout (the immediate `sleep` against a hanging stream) leaves no file;
  - a blocked `remoteAddress` leaves no file.
- Verify: `swift test --filter AssetDownloaderTests`. The suite has no sleeps and stays well under a second; check its runtime.

## Step 6: URLSession fetcher (EditRunKit)
- `URLSessionAssetFetcher` is placed next to `URLSessionDocsFetcher`:
  - an ephemeral configuration from `URLSessionTransport.makeConfiguration()` with `httpCookieStorage = nil`, `httpCookieAcceptPolicy = .never`, `httpShouldSetCookies = false`, `urlCredentialStorage = nil` and `urlCache = nil`;
  - a 60 s resource timeout as a backstop;
  - the redirect delegate returns nil, so the 3xx reaches the downloader;
  - the data delegate yields chunks;
  - the remote address comes from `URLSessionTaskTransactionMetrics.remoteAddress`;
  - a credential challenge is cancelled.
- `static func makeRequest(_ url: URL) -> URLRequest` sets:
  - the generic `User-Agent` (see open question 1);
  - `Accept: */*`;
  - `httpShouldHandleCookies = false`;
  - no other headers.
- Failing test (`URLSessionAssetFetcherTests`, pure, no network): `makeRequest` has exactly the expected headers, no `Cookie` or `Authorization`, and cookies off; the configuration has no cookie storage, no credential storage and no cache.
- Verify: `swift test --filter URLSessionAssetFetcherTests`

## Step 7: runner wiring, caps, records and log rows
- `AgentRunner` gains an injected `assets: AssetDownloading?`. When it is nil (`EvalRunner`, older paths), the result is "Downloads aren't available here."
- `Caps.maxDownloads = 10`. Every `download_asset` call counts, success or failure (see open question 3). The 11th call returns `downloadCapReached` as an `isError` tool result.
- `Progress` gains `downloads` (read with `decodeIfPresent`).
- `AgentLogEntry.Kind` gains `assetWritten(name:bytes:)`, `assetDownloaded(name:bytes:host:)` and `assetDeleted(name:)`. `record(_:of:)` (`AgentRunner.swift:605`) maps the new effects to them.
- `AgentLogPresentation`:
  - rows "Wrote data.json (4 KB)" and "Downloaded photo.jpg (1.2 MB) from upload.wikimedia.org", using `AssetSize`;
  - the `callRow` names table gains `write_asset` and `download_asset`;
  - the call row is hidden when the effect row follows, as for `write_file` (`:137-146`).
- `AgentRunRecord` gains optional `downloads: [AssetDownloadRecord{host, bytes, name}]` and `assetsWritten: [AssetWriteRecord{name, bytes}]` (see open question 4). `AgentThread`'s request summary gains `downloads?`.
- Failing tests:
  - `AgentRunnerTests` with `ScriptedBackend` and a fake downloader: 11 calls give 10 results and then the cap error; a nil downloader gives the unavailable text; the counters reach `Progress` and the record;
  - `AgentLogPresentationTests`: both row strings;
  - `AgentRunRecordTests`: the new fields round-trip, and an old record with neither field decodes, following the pattern at `:40`;
  - an old thread fixture decodes.
- Verify: `swift test --filter 'AgentRunner|AgentLogPresentation|AgentRunRecord|AgentThread'`

## Step 8: packager copies assets; unchanged sources skip compiling
- Move `GuestPackager` to `ERK/Build/GuestPackager.swift` (mechanical; the host imports it).
- `package(executable:spec:assets: [URL], into:)` copies each asset to the `.app` root (`copyItem`, so APFS clones it) and returns `GuestPackage` with `assets: PackagedAssets{names, totalBytes}`.
- New `ERK/Build/BuildReuse.swift`:
  - `SourceDigest.compute(files: [(name, Data)], salt: String) -> String` is a SHA256 (CryptoKit) over the sorted names and contents. The salt holds the module name, bundle ID, target triple, `BuildArgs` and the app's build number, so a toolchain update invalidates the cache.
  - `BuildReuse.decide(digest:, last: LastBuild?, executableExists: Bool) -> .compile | .reuse(URL)`.
- `LastBuild` (`Project.swift:59`) gains optional `sourceDigest` and `executablePath`, the latter relative to the project, under `<project>/.build/<Name>`. Both are written only on a successful link.
- `BuildPipeline.run` (host):
  - compute the digest from the snapshot;
  - on `.reuse`, skip the frontend and link stages and copy the cached executable;
  - always package with the current assets;
  - `result.json` gains `compileSkipped: Bool` and `assets {names, totalBytes}`;
  - after a successful link, copy the executable to `.build/`.
- Installation is unchanged; `GuestInstaller` re-signs (finding 3).
- Failing tests:
  - `ERKT/Build/GuestPackagerTests.swift`: the assets land at the root with identical bytes; the totals are correct; an empty asset list gives an `.app` matching today's;
  - `BuildReuseTests`:
    - the same sources give `.reuse`;
    - one changed byte, a renamed file, a changed salt, a failed last build, a missing executable or a nil `last` each give `.compile`;
    - the asset contents are not part of the digest (an asset-only change gives `.reuse`).
  - `LastBuild` decodes without the new fields.
- Verify: `swift test --filter 'GuestPackager|BuildReuse|ProjectStore'`, then `heavy scripts/build-host.sh` (background).

## Step 9: agent prompt
- `AgentPrompt.system` gains a short **Assets** section after **Design**:
  - assets sit at the root of the app bundle; load them with `Bundle.main.url(forResource:withExtension:)`, `UIImage(named:)` → `Image(uiImage:)`, `JSONDecoder`, `AVPlayer`;
  - fonts: register with `CTFontManagerRegisterFontsForURL`; `.mlmodel`: compile with `MLModel.compileModel(at:)`;
  - prefer drawing simple graphics in SwiftUI over downloading;
  - only download from sources the user named, or from well-known public-domain or permissively licensed sources;
  - mention each download in the summary;
  - the limits: 1 MB per write, 10 MB per file, 50 MB per project, 10 downloads per request.
- The **Tools** section names `write_asset` and `download_asset`.
- Failing tests (`AgentPromptTests`):
  - `everyOfferedToolIsNamedInThePrompt` fails until the tools are named;
  - the section contains `Bundle.main`, `CTFontManagerRegisterFontsForURL`, `MLModel.compileModel` and the licensing and summary lines.
- Verify: `swift test --filter AgentPromptTests`

## Step 10: Assets UI (TDD exception: SwiftUI styling)
- `ProjectView` / `FileListView`:
  - a second section, **Assets**, listing name and `AssetSize`;
  - a 44 pt thumbnail for image kinds, made with `CGImageSourceCreateThumbnailAtIndex` off the main thread and cached per name and modification date;
  - a document symbol for other kinds.
- Swipe and context-menu Delete open the existing `confirmationDialog` (`ProjectView.swift:76`). Generalise `fileToDelete` to an enum `.swift(name)` / `.asset(name)`.
- The list refreshes on load and when an agent run finishes. The section is hidden when there are no assets.
- The host wires `AssetDownloader(fetcher: URLSessionAssetFetcher(), resolver: SystemHostResolver(), …)` into the chat session's runner. `AgentChatSession` and `EvalRecorder` write the new record fields.
- Verify:
  - `heavy scripts/build-host.sh`;
  - a new seeded screen in the style of `sim-home-screens.sh` (`-assets-screens`: a project with `photo.png`, `data.json` and `beep.wav`, and a chat log containing a write row and a download row);
  - screenshots in light and dark mode, inspected at native pixels and posted to the orchestrator.

## Step 11: simulator e2e and the real-download smoke
- **Scripted e2e:** extend `AgentE2E.swift` `Script.steps` after the existing fix-build:
  1. `write_asset data.json` (text) holding a 3-card deck;
  2. `download_asset https://fixture.invalid/tiny.png` (`StubAssetFetcher` returns an embedded 1×1 PNG, about 70 bytes; `StubResolver` maps `fixture.invalid` to a public test address such as `93.184.216.34`);
  3. `write_file` with code that loads both from `Bundle.main` and prints `OSWASSET cards=3 image=1x1`, followed by `fflush`;
  4. `build`, then `run(seconds: 3)`;
  5. `write_asset data.json` with 4 cards;
  6. `build`.
- `AgentE2EVerdict` gains checks:
  - the last packaged `.app` contains `data.json` (4-card bytes) and `tiny.png` (exact bytes);
  - the final `result.json` has `compileSkipped == true`, and the earlier one `false`;
  - the guest `output.log` contains the `OSWASSET` line;
  - `agent.json` `downloads == [{host:"fixture.invalid", bytes:N, name:"tiny.png"}]` and `assetsWritten` has 2 entries;
  - the existing `designGuideReads`/`docsLookups` checks still pass.
- Failing first: `AgentE2EVerdictTests` gains cases for a missing asset in `.app` and for `compileSkipped == false` on the asset-only build.
- **Real-download smoke:** new launch flag `-assets-probe` (`host/Sources/AssetsProbe.swift`, modelled on `DocsProbe.swift`) and `scripts/sim-assets-probe.sh`. No Claude call. The probe:
  - uses the real `URLSessionAssetFetcher` and `SystemHostResolver` to download one pinned small public-domain image from upload.wikimedia.org (URL and licence recorded in the script, under 100 KB);
  - checks that `https://localhost/x.png` and `https://127.0.0.1/x.png` are blocked before any connection;
  - writes `assets-probe.json` with results, bytes and elapsed time.
- Verify:
  - `heavy scripts/build-host.sh && heavy scripts/sim-agent-e2e.sh` (background);
  - `scripts/sim-assets-probe.sh`;
  - integration gate: the full `cd host/EditRunKit && swift test` and `heavy scripts/sim-agent-chat-e2e.sh`.

## Step 12: docs/history/RESULTS.md (after the orchestrator's live Haiku run and Evan's device pass)
- A section covering:
  - the smoke result;
  - the e2e verdict, including build time for the compile-skip run against a full build;
  - the live run's cost (the orchestrator runs it);
  - the device verdict, marked "pending device" until Evan's runs zip arrives.

## Overlap with more-frameworks
- `AgentPrompt.swift`: frameworks edits the **Target** section and this plan adds a new **Assets** section, so the edits shouldn't collide.
- `RunsExporter`: unchanged here. It already exports `result.json` and `agent.json`, and asset files are binaries, which it skips.
- Core ML: an `.mlmodel` is accepted as an asset whenever this merges, but the guest's `MLModel.compileModel` only builds once CoreML is in the slice (frameworks spec).

## Risks and open questions
**Risks**
- **DNS rebinding / TOCTOU.** The guard resolves first and URLSession resolves again. The `remoteAddress` check runs after the transfer and before the commit, so a rebound response is discarded and never reaches `read_file` or the Claude API. A GET to a LAN host can still happen. Pinning the connection to the checked IP with Network.framework would close that gap, but is out of scope unless the orchestrator asks for it.
- **`remoteAddress` can be nil** (proxy or VPN). Treat it as "not blocked" if the pre-connect check passed, and record it in the probe. Failing closed would break downloads behind proxies.
- **Wikimedia rejects some generic User-Agents** (it asks for a contact address). If the smoke gets a 403, that decides open question 1.
- **Compile reuse is a new cache.** A stale executable after a toolchain change is covered by the build number in the salt. The e2e asserts that a source change after an asset-only build still compiles.
- **The real resolver and the URLSession adapter are covered only by the smoke and the device run.** All policy is in the faked `AssetDownloader`.

**Open questions (the spec leaves these undecided; recommendations given)**
1. **User-Agent string.** The spec says "generic". Recommendation: `OnDeviceSwift-Assets/1`, with no user or device data. Add the studio contact URL only if Wikimedia rejects it, since that is a project contact, not user data.
2. **Does the 50 MB project cap also bind `write_asset`?** The spec states it under downloads. Recommendation: yes, a single project-wide total for both. Otherwise repeated 1 MB writes could pass it.
3. **What counts toward the 10-download cap?** Recommendation: every `download_asset` call, including rejected and failed ones, so a retry loop can't probe hosts without limit.
4. **Shape of `assetsWritten`.** The spec gives no shape. Recommendation: `[{name, bytes}]`, which mirrors `downloads`. A plain count would lose which files changed.
5. **May `download_asset` overwrite an existing asset?** The spec says so only for `write_asset`. Recommendation: allow it, as `write_asset` does, with the cap computed excluding the replaced file's bytes.
6. **Do the extra blocked ranges match the spec's intent?** The spec names private, loopback and link-local ranges. This plan also blocks CGNAT, ULA, multicast, unspecified, IPv4-mapped and NAT64 addresses. Recommendation: keep them, since they are the same class of risk.
7. **Should Swift file rows in `list_files` show sizes too?** The spec mentions sizes only for assets. Recommendation: leave the Swift format unchanged.

## Orchestrator resolutions (2026-12-05)
1. **User-Agent:** `Appwright/1 (+https://github.com/blackpaw-studio/appwright)`. This is the project URL, not user or device data. It meets Wikimedia's UA policy and is still generic.
2. **Project cap:** the 50 MB cap applies to `write_asset` as well as downloads, as one project-wide total.
3. **Download cap:** every `download_asset` call counts toward the 10-download cap, including rejected and failed calls.
4. **`assetsWritten` shape:** `[{name, bytes}]`.
5. **Overwriting:** `download_asset` may overwrite an asset. The replaced asset's bytes are left out of the cap check.
6. **Blocked ranges:** keep the extra ranges (CGNAT, ULA, multicast, unspecified, mapped, NAT64).
7. **`list_files`:** the Swift rows are unchanged.
- **Accepted risk:** a TOCTOU window remains between the DNS check and the connection. The post-transfer `remoteAddress` check discards the response before it is committed. Pinning the connection with Network.framework is a follow-up.
- **Plan size:** the GuestPackager move into EditRunKit and the compile-reuse cache are in scope. They are how the spec's "asset-only change skips compiling" is met.

## Review outcome (2026-12-05)
- **Fixed, P1:** the `.gitignore` rule `build/` swallowed `EditRunKit/Build/`. The remoteAddress check failed open because the delegate was held weakly and a nil peer was allowed; it is now fail-closed. The `.tmp` purge killed active downloads; it now sweeps only files older than 15 min.
- **Accepted risks:**
  - An Assets or `.tmp` directory symlink escape. Nothing creates symlinks: the project lives in the sandbox and user import is out of scope.
  - The fetcher buffers on the producer side without a bound. It is capped in practice by the consumer abort at 10 MB.
  - The BuildReuse cache path isn't validated. The path is app-written, under `.build/`.
  - The DNS→connect TOCTOU window. It is mitigated by the fail-closed peer check before commit.
