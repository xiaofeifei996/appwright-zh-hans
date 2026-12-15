# Plan: Get the iOS SDK from Apple, on device

**Spec:** `docs/specs/2026-12-09-sdk-from-apple.md`. The spec is the source of truth. **Branch:** `leo/sdk-from-apple` from main.

## Facts this plan relies on (from exploring the repo)
- **Spike branch `leo/xip-range-probe-7261`:** `xip_range_probe.py` has `Fetcher`, `parse_toc`, `walk_chunks`, `ChunkTable` and `iter_entries`. `xip_full_scan.py` has `scan_to_index`. Tests are unittest; `build_xip` in the test file builds a synthetic xar+pbzx+cpio and runs a Range server.
- **What the full-scan JSONL lacks:** each row is `[path,start_chunk,end_chunk,mode,size,ino,nlink,target]`. It has no offset within the run, no sha256, no raw flag and no xar heap offset. The index builder has to compute those itself.
- **`.slice-files.txt` doesn't exist.** `work/dist/slice/iphoneos` holds 3,256 files (87 MB). The spec says 2,932 entries; see open question 1.
- **EditRunKit:** swift-tools 6.0, iOS 17 / macOS 14, swift-testing.
  - Existing pieces to reuse: `HTTPTransport` and URLProtocol stubs (`FirehoseProtocol`), `MachOHash.sha256Hex`, `ZipWriter` (writer only), and `GzipInflater` (Compression ZLIB).
  - There is no free-space check and no first-run gate today.
- **Where the SDK path is built today:**
  - `Runner.swift:134` (`resources/SDK/<sdkName>`);
  - `BuildEnv.sdk`, read by `BuildArgs.swift:59/80/95-96`;
  - the composition root, `App.swift` `init` → `RuntimeServices.live`.
- **Settings:** routing goes through `SettingsDestination` (`SettingsStack.swift:5`). Demo screens are selected with `-settings-demo <scene>` (`SettingsDemo.swift:10,111`).

## Index format v1 (`scripts/sdk-index/iphoneos-27.2.json`)
- **One canonical JSON document:** sorted keys, no whitespace, about 400 KB.
- **Top level:**
  - `format: 1`, `sdkName: "iphoneos"`, `sdkVersion: "27.2"`, `xcodeBuild`;
  - `xip: {url, size, contentOffset, contentLength}`. `contentOffset` is the absolute file offset of the xar `Content` heap data;
  - `sdkPrefix`: the in-archive path of `iPhoneOS27.2.sdk/`, which is stripped from entry paths;
  - `totals: {downloadBytes, installedBytes, files}`.
- **`chunks[]`** (needed chunks only, sorted by `i`): `{i, off, clen, ulen, uoff, raw}`.
  - `off` is absolute in the .xip.
  - `uoff` is the chunk's offset within the decompressed pbzx stream.
- **`entries[]`** (sorted by `hdr`): `{path, kind: file|dir|symlink, mode, target?, chunk, hdr, size, sha256?, transform?}`.
  - `hdr` is the cpio header offset within the decompressed stream, so the offset within its run is `hdr - chunks[run.first].uoff`.
  - `chunk` is the chunk that contains `hdr`.
  - `sha256` is the hash of the **final written bytes**, after the transform. That lets the download and the Mac zip import verify the same way, and it checks the Swift tbd port against the Python one.
  - `transform: "tbd-arm64"` is set only where the rewrite changes the bytes.
- **Invariants (the builder enforces them and the app validates them):**
  - Every chunk from `chunk` to the end of each entry's data is in `chunks`.
  - Paths are relative, NFC, with no `..` or leading `/`.
  - Symlink targets resolve inside the root.
  - There are no duplicate paths.
- **Integrity:** the app pins the sha256 of the canonical bytes in `SDKCatalog` (sdkVersion → index sha256 + resource name). The bundled copy and the published copy are both checked against that pin. The `format` field gates parsing: an unknown major version fails as "update the app".

## Steps
Steps 2, 4 and 5 can run in parallel after step 1. Steps 3 and 6 to 10 follow in order. Step 13 (UI) can start once the step 11 interfaces are committed.

**1. Promote the spike and build the index (Python)**
- **Files:**
  - Cherry-pick the spike files into `scripts/sdk-index/xip_format.py`, keeping only the parse and walk code; the probe CLI stays on its branch.
  - New `scripts/sdk-index/build_sdk_index.py`. Inputs: `--xip <local>`, `--url`, `--slice-dir work/dist/slice/iphoneos` (this defines the entry set), `--out`.
    - Walk the TOC, then the chunks.
    - Stream the cpio with stream-absolute `hdr` offsets.
    - Hash each needed entry's bytes after the transform. Import `add_arm64_to_tbd_targets` from `make-sdk-slice.py`; do not copy it.
    - Write canonical JSON and print its sha256.
  - New `scripts/sdk-index/make_fixture.py`: writes a tiny synthetic .xip plus its index into `host/EditRunKit/Tests/EditRunKitTests/Fixtures/SDKIndex/`. The fixture has about 6 chunks, mixes xz and raw, has an entry spanning a chunk boundary, a symlink, a dir and a .tbd, and stays under 64 KB.
  - New `docs/sdk-index-format.md`.
- **Failing test first:** `scripts/sdk-index/test_build_sdk_index.py::test_entry_offsets_and_hashes_match_synthetic_xip`, using the spike's `build_xip`. Further tests:
  - a spanning entry pulls both chunks into `chunks`;
  - the tbd hash is the hash after the transform;
  - a slice path missing from the xip makes the builder fail.
- **Verify:**
  - `python3 -I -m unittest discover scripts/sdk-index`.
  - Run against `downloads/Xcode_27.2.xip` (under `heavy`, in the background). The counts must match the slice (3,256 files plus dirs and symlinks) and come close to the spec's 157 chunks and about 302 MB.
  - Commit the index and record its sha256.

**2. Vendor liblzma, decoder only (`CLZMA` C target)**
- **Approach:** a pinned **xz 5.8.x** release; avoid 5.6.0 and 5.6.1. `scripts/vendor-xz.sh` downloads the tarball, checks its sha256, and copies only the decoder subset into `host/EditRunKit/Sources/CLZMA/`:
  - common;
  - check: crc32, crc64, sha256;
  - lz decoder, lzma/lzma2 decoder, rangecoder;
  - stream/block/index_hash decoders;
  - simple filters only if the real index shows they are used.
  - It also adds a hand-written `config.h` (no threads, no encoders) and a `module.modulemap`.
- **`Package.swift`:** add target `CLZMA` with `cSettings: HAVE_CONFIG_H`. `EditRunKit` depends on it.
- **Licence note:** liblzma is **0BSD** since 5.6.0; earlier releases were public domain, so the spec's wording is slightly out of date. 0BSD needs no attribution. Add `licenses/xz-liblzma.txt` and a NOTICE line anyway.
- **Swift side:** `SDK/Decode/XZDecoder.swift`.
  - `struct XZDecoder { init(memLimit: UInt64 = 64 MiB); mutating func feed(_ bytes: UnsafeRawBufferPointer, emit: (UnsafeRawBufferPointer) throws -> Void) throws; func finish() throws }` wraps `lzma_stream_decoder`.
  - It errors on truncated input, trailing garbage, a check-type mismatch, and memlimit.
- **Failing test first:** `XZDecoderTests.decodesFixtureChunkInPieces`, which feeds the input 1 byte, then 7 bytes, then the rest, and compares with the expected output. Also `rejectsCorruptStream` and `rejectsTruncatedStream`.
- **Verify:** `swift test --filter XZDecoder` on macOS. Building the iOS target with `xcodebuild` for generic/platform=iOS confirms the C target compiles for arm64.

**3. Index model and loader**
- **Files:** `SDK/Index/SDKIndex.swift` (Codable, immutable structs), `SDKIndexLoader.swift`, `SDKCatalog.swift` (pins).
- **Interfaces:**
  - `SDKIndexLoader(bundled: IndexSource, remote: IndexSource?, pin: SDKCatalog.Pin).load() async throws -> SDKIndex`. It uses the bundled copy first, falls back to the remote one, and checks the hash before decoding.
  - `SDKIndex.validate()` enforces the invariants above.
  - `SDKIndex.runs: [ChunkRun]` holds the maximal groups of consecutive chunk indices.
- **Failing test first:** `SDKIndexTests.rejectsHashMismatch`. Also `rejectsParentTraversalPath`, `rejectsSymlinkEscapingRoot`, `rejectsUnknownFormat`, `groupsAdjacentChunksIntoRuns`.

**4. tbd transform port**
- **Files:** `SDK/Decode/TBDTransform.swift`, with `static func addArm64Targets(_ text: String) -> String`.
- **Failing test first:** `TBDTransformTests.matchesPythonVectors`. The vectors file `Fixtures/SDKIndex/tbd-vectors.json` holds input/output pairs that `make_fixture.py` generates by running the Python function on real-shaped snippets: an `arm64e.x1` drop, an existing `arm64-ios` left as is, and non-ios lists left unchanged.

**5. pbzx run decoder**
- **Files:** `SDK/Decode/PBZXRunDecoder.swift`.
- **What it does:** it is a streaming state machine fed the compressed bytes of one run, in arbitrary splits. It knows each chunk's `clen`, `ulen` and `raw` from the index. It emits decompressed bytes with their stream offset and reports `chunkCompleted(i)`.
- **Errors:** `ulen` mismatch, or a chunk that ends before `clen`.
- **Failing test first:** `PBZXRunDecoderTests.decodesMixedRawAndXZRun`. Also `reportsChunkBoundaries` and `failsOnShortChunk`.

**6. Streaming cpio extractor (index-driven)**
- **Files:** `SDK/Decode/CPIOExtractor.swift` and `ODCHeader.swift`.
- **What it does:**
  - It consumes `(offset, bytes)` and is told the run's sorted entries.
  - It skips to each `hdr` and parses the 76-byte odc header. That header can straddle chunk boundaries, so it keeps a small carry buffer.
  - It checks that the name and size match the index (a mismatch is `.indexMismatch`), then streams the data to a sink.
  - It never parses entries that aren't in the index.
- **Interface:** `protocol EntrySink { func begin(_ e: SDKIndex.Entry) throws; func write(_ bytes) throws; func end() throws }`.
- **Failing test first:** `CPIOExtractorTests.extractsEntrySpanningChunkBoundary`. Also `headerSplitAcrossFeeds`, `symlinkTarget`, `nameMismatchFails`.

**7. Entry writer and verifier**
- **Files:** `SDK/Install/StagingEntryWriter.swift`, which implements `EntrySink`.
- **What it does:**
  - It creates dirs and symlinks from the index, never from the archive.
  - It streams files to `<staging>/<path>.part` with an incremental `SHA256` (CryptoKit).
  - Entries with `transform` are buffered (tbds are small), transformed, then hashed.
  - If the hash matches, the file is renamed into place and the journal records it. If not, the part file is deleted and `.checksumMismatch(path)` is raised.
  - It resolves paths through a containment check against the staging root.
- **Failing test first:** `StagingEntryWriterTests.checksumMismatchLeavesNoFile`. Also `appliesTbdTransformBeforeHash` and `refusesPathOutsideRoot`, the second using a hand-made bad entry that bypasses `validate`.

**8. Fetch plan, with merging and resume (pure)**
- **Files:** `SDK/Install/FetchPlan.swift`, with `FetchPlan.make(index:, journal: InstallJournal) -> [RangeRequest]`.
- **Merging:** consecutive needed chunks merge into one request. The xar heap is contiguous, so a merged request covers `off(first) ..< off(last)+clen(last)`.
- **Resume:** a run whose entries are all in the journal is dropped. A partial run restarts at the chunk holding the header of its first unfinished entry, which is chunk granularity.
- **Failing test first:** `FetchPlanTests.mergesAdjacentChunks`. Also `splitsAtGaps` and `resumesFromFirstIncompleteEntryChunk`.

**9. Range fetcher and session**
- **Files:**
  - `SDK/Session/AppleSession.swift`:
    - `struct AppleDownloadCookie: Sendable`. `name` and `value` are private, and `description`, `debugDescription` and `customMirror` all return `"<redacted>"`.
    - `protocol AppleSessionProvider: Sendable { func downloadCookie() async throws -> AppleDownloadCookie }`.
  - `SDK/Install/RangeTransport.swift`: `protocol RangeTransport { func bytes(url:, range:, cookie:) async throws -> AsyncThrowingStream<Data>, ResponseInfo }`. The URLSession implementation:
    - uses an ephemeral config with `httpShouldSetCookies = false`, `httpCookieStorage = nil` and `urlCache = nil`;
    - sets the `Cookie` header itself;
    - blocks redirects in `willPerformHTTPRedirection` so the classifier sees them.
  - `ResponseClassifier.swift` (pure):
    - 206 with a matching `Content-Range` → ok;
    - 200 → `.rangeUnsupported`;
    - 401/403, or a 3xx to idmsa/`/account` → `.sessionExpired`;
    - a 3xx to the terms page, or a `text/html` body → `.agreementRequired(url)`;
    - URLError offline codes → `.offline`.
  - `SDKDownloadError.swift`: the user-facing cases. They never carry headers or the cookie.
- **Concurrency:** `RangeFetcher` runs `withThrowingTaskGroup` with at most 4 in flight. Each request streams decoder → extractor → writer, so it holds one small buffer and never a whole chunk. Progress counts compressed bytes.
- **Failing test first:** `RangeFetcherTests.expiredSessionSurfacesSessionExpired`, against `LocalRangeServer`. This is a URLProtocol stub in Tests that serves the fixture .xip and honours `Range`, with scripted faults: drop after N bytes, 403, 302 to login, 302 to terms, 200 that ignores the range. More tests:
  - `neverMoreThanFourInFlight`;
  - `cookieNeverAppearsInErrorsOrDescriptions`, which formats every error and the cookie and asserts the secret is absent;
  - `agreementRedirectClassified`.

**10. Staging, storage check and atomic swap**
- **Files:**
  - `SDK/Install/StagingArea.swift`:
    - root `Application Support/SDK/.staging-iphoneos-<ver>/`;
    - `InstallJournal`, the completed entry paths, persisted after each run;
    - `commit()` writes `.sdk-manifest.json` (version, index sha, totals), then renames staging to `iphoneos-<ver>`, moving any existing dir to `.trash-*` first, then removes the trash;
    - `removeOtherVersions()`.
  - `StorageCheck.swift`: an injected `FreeSpaceProvider`. The live one uses `volumeAvailableCapacityForImportantUsageKey`. It requires 1.5 × `downloadBytes`.
- **Failing test first:** `StagingAreaTests.commitIsAtomicWhenTargetExists`. Also:
  - `interruptedCommitLeavesOldSDKUsable`, simulated by a failing FileManager shim;
  - `journalSurvivesReopen`;
  - `insufficientStorageFailsBeforeFetching`.

**11. SDK locator and installer orchestration**
- **Files:**
  - `SDK/SDKLocator.swift`: `SDKLocator(appSupport:, bundleResources:, catalog:)`.
    - `status(for sdkName) -> .installed(URL, version, bytes) | .outdated(version) | .missing`.
    - `sdkPath(for:) throws -> String`.
    - For `iphoneos` it checks the installed manifest first, then a bundled `SDK/iphoneos` if one exists (dev only). `iphonesimulator` always resolves from the bundle.
  - `SDK/Install/SDKInstaller.swift`: an actor with `progress: AsyncStream<InstallProgress>`, `start()`, `pause()` (cancels tasks and keeps the journal), `cancel()` (deletes staging) and `delete()`. It wires the loader, storage check, plan, fetcher, staging, commit and `removeOtherVersions`.
- **Failing test first:** `SDKInstallerTests.resumesAfterInterruptionWithoutRefetchingDoneChunks`. The fault drops the connection mid-run; the test then asserts which byte ranges were requested on the second pass. Also `endToEndFixtureInstallsVerifiedTree` and `locatorReportsMissingThenInstalled`.

**12. E2E against the real .xip (macOS)**
- **Files:**
  - Package executable target `SDKFetchE2E` (like `GuestCaptureProbe`): `sdk-fetch-e2e --url <u> --index <json> --out <dir>`, using a dummy cookie.
  - `scripts/sdk-e2e.sh`:
    - starts the spike's Range server (`make_handler`, moved to `scripts/sdk-index/range_server.py`) on `downloads/Xcode_27.2.xip`;
    - runs the tool, then `diff -r --no-dereference <out>/iphoneos-27.2 work/dist/slice/iphoneos`;
    - confirms the server logged about 61 requests and about 302 MB served.
- **Verify:** run `heavy scripts/sdk-e2e.sh` in the background. A zero diff is the gate; if it fails, record it as a defect. Clean up `<out>` afterwards.

**13. Mac zip import**
- **Files:**
  - `scripts/make-sdk-slice.py --zip <out.zip>`: a deflated Python `zipfile` of the slice, no ZIP64 (87 MB).
  - `SDK/Import/ZipReader.swift`: a central-directory reader supporting stored and deflate (raw deflate via Compression ZLIB, as in `GzipInflater`), streaming entries.
  - `SliceZipImporter.swift`: writes **only** index paths through `StagingEntryWriter`, reusing its hashing and containment. Dirs and symlinks come from the index, and the zip's own symlinks are ignored.
  - Errors: `.missingEntry`, `.unexpectedEntry` (reported but not written), `.checksumMismatch`.
- **Failing test first:** `SliceZipImporterTests.rejectsTamperedFile`. Also `importsFixtureZip` (built with `ZipWriter`) and `ignoresZipSlipEntry`.

**14. Wire BuildArgs and Runner, and drop SDK/iphoneos from the IPA**
- **Files:**
  - Have the implementer grep for `"SDK/` across `host/` and EditRunKit and list every site in the commit. Known sites: `Runner.swift:134`, and wherever `BuildEnv(sdk:)` is constructed.
  - Inject `SDKLocator` through `RuntimeServices.live` and `BuildService(paths:)`, with no globals.
  - `scripts/bundle-resources.sh:23`: copy `slice/iphoneos` only when `BUNDLE_IPHONEOS_SDK=1`; the default is off. Simulator behaviour (:24-26) is unchanged.
  - `scripts/build-device-ipa.sh`: fail the build if `Payload/*.app/SDK/iphoneos` exists.
- **Failing test first:** `BuildEnvTests.sdkPathComesFromLocator`, using a temp installed SDK.
- **Verify:** a simulator build plus the existing sim E2E still builds and runs a sample. The `-sdk` path must point at the bundled iphonesimulator.

**15. Host UI** (`host/Sources/UI/SDK/`, plus the model in `host/Sources/SDK/`)
- **`SDKSetupModel` (@Observable):** wraps the installer, locator and session.
  - States: missing / outdated / signingIn / downloading(progress, paused) / error(SDKDownloadError) / installed.
  - It is injected into the environment from `App.swift`.
- **`AppleSignInWebView` (UIViewRepresentable):**
  - Uses `WKWebsiteDataStore.nonPersistent()` and loads `developer.apple.com/account`.
  - After sign-in it navigates to the services-account download URL for the pinned .xip. It cancels the navigation response for the .xip itself in `decidePolicyFor navigationResponse`.
  - It reads only `ADCDownloadAuth` from `WKHTTPCookieStore` (observer plus `getAllCookies`) into `InMemoryAppleSession: AppleSessionProvider`.
  - It never stores or logs the cookie, and the data store is dropped when the view goes away.
- **Screens:**
  - `GetSDKView`: the why text, about 300 MB, the free storage needed, a "Sign in with Apple ID" primary button, and "Import from a Mac" via `fileImporter(.zip)`.
  - `SDKDownloadView`: a `ProgressView` with MB/total, Pause/Resume and Cancel.
  - `SDKErrorView`: plain copy per case. Session expired → "Sign in again". Agreement → "Open the agreement" (`openURL`). Offline. Storage (with the needed vs free figures). Checksum → "Retry".
  - Presentation: shown as a sheet on first launch when status is `.missing` or `.outdated`, dismissable.
- **Settings:** add `SettingsDestination.iosSDK` and an "iOS SDK" row in `SigningRuntimeView`. The row shows version and size, Re-download, and Delete (with a destructive confirmation).
- **Gating:**
  - The `ProjectView.swift:527` Run button is disabled when the SDK is missing, with an inline "Get the iOS SDK" button.
  - `AgentTools` takes `isBuildAvailable`. When it is false, the build and run tools (the implementer inventories every tool that reaches `BuildService`) are left out of the definitions. A stale call returns an "iOS SDK not installed" tool error.
  - **Failing test first:** `AgentToolsTests.buildToolsAbsentWhenSDKMissing`. Also assert the strict count stays at 20 or fewer.
- **Demo scenes:** add `sdk-missing`, `sdk-downloading`, `sdk-error-session`, `sdk-error-storage` and `sdk-installed-row` to `SettingsDemoScenario`. New `scripts/sim-sdk-screens.sh` mirrors `sim-settings-screens.sh` (light, dark, AX5) and cleans up its simulators.
- **Verify:** inspect the screenshots against the HIG before they reach Evan. Device sign-in and the real download go into Evan's batch retest list (`work/dist/s15-retest.md`).

**16. Integration gate**
- Run the full EditRunKit `swift test` (under `heavy`), the index builder tests, `scripts/sdk-e2e.sh`, the sim screens, and a device IPA build (`build-device-ipa.sh`, which queues itself).
- Check that the IPA size dropped by about 87 MB.
- Run a fresh-context `review.security` on the cookie, WebView, path containment and zip code (time-capped, falling back to an Opus review per the memory note), then `review` on the rest.
- Publishing the index to R2 needs Evan's approval, so the exact commands are shown first.

## Risks
- **Download cookie flow:** the services-account URL and the exact `ADCDownloadAuth` behaviour on a free Apple ID are unverified on device. The classifier rules for agreement and expired-session are inferred, so capture real responses (status and Location only, never cookies) during Evan's batch test.
- **pbzx check type and filters:** if they aren't CRC64 + LZMA2, the vendored subset grows. The builder in step 1 should print the check and filter set seen in the real chunks.
- **Entry-count mismatch:** the slice has 3,256 files and the spec says 2,932 entries. Step 1 settles which is right, and the E2E diff is the arbiter.
- **Downloads only run in the foreground,** so iOS may suspend a locked-screen download. Resume makes that recoverable, not seamless.
- **Atomic swap while a build reads the old SDK:** the rename is atomic, but removing the trash during a running build could break it. Defer trash removal until no build is in flight; the installer queries `BuildService` for that.
- **CPU and memory:** parallel xz decode across 4 streams costs about 4 × the decoder dictionary size (likely 8–64 MB each). Cap memlimit and measure in the E2E with `/usr/bin/time -l`.

## Open questions
1. Is the entry set what `work/dist/slice/iphoneos` holds (3,256 files plus dirs and symlinks), or the spec's 2,932? The plan uses the slice and reports the difference.
2. Apple's `Compression` framework (`COMPRESSION_LZMA`) decodes .xz streams on iOS with no vendoring. Worth a one-test check against the real chunks before step 2? The spec says to vendor liblzma, so the plan does unless the orchestrator or Evan decides otherwise.
3. Should dev device builds keep `BUNDLE_IPHONEOS_SDK=1` as an escape hatch? The plan includes it, default off; drop it if it's unwanted.
4. Index hosting (R2 now vs GitHub Pages later) is unchanged from the spec. The remote URL is a constant in `SDKCatalog`, and the bundled copy is enough to ship.

## Resolved (orchestrator)
1. **Entry set:** whatever the current `work/dist/slice/iphoneos` holds (3,256 files plus dirs and symlinks). The spec's 2,932 came from the older s21 list. The E2E diff is the arbiter.
2. **xz decoder:** step 2 starts with one test of Apple `Compression` (`COMPRESSION_LZMA`, xz container) against real chunks from the 27.2 .xip.
   - If it decodes them all, including incremental feeds, use it and skip vendoring.
   - Otherwise vendor liblzma as planned.
   - This is a small deviation from the spec, which said vendored liblzma; the goal, a correct xz decode, is unchanged.
3. **Escape hatch:** keep `BUNDLE_IPHONEOS_SDK=1`, default off.
4. **Index hosting:** ship with the bundled index only. `SDKCatalog`'s remote URL stays nil until public hosting is decided.
