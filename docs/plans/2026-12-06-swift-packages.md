# Plan: Swift packages for built apps (spec `docs/specs/2026-12-06-swift-packages.md`)

All new logic goes in `host/EditRunKit/Sources/EditRunKit/Packages/` and is tested in `host/EditRunKit/Tests/EditRunKitTests/Packages/` with Swift Testing.
- `T=cd host/EditRunKit && swift test --filter`
- `APP` = the `heavy xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift` build step from `scripts/sim-agent-e2e.sh`, run in the background.

## Decisions needed before step 5 (details under Risks)
- **A. swift-algorithms can't be built under the spec as written.** It needs `RealModule` from swift-numerics, which depends on `_NumericsShims`. That is a C target, but a header-only one: its `.c` file only `#include`s the header.
- **B. Current swift-collections (1.7.x) has a manifest the parser can't read.** It is built from `let targets: [CustomTarget]` and `.map { $0.toTarget() }`. **Fix:** none within the spec; it would fail with "Can't read this package's Package.swift".
- **C. swift-argument-parser ends its manifest with an `#if os(macOS) package.targets.append(…)` block.**

Both of Evan's device prompts (swift-algorithms and swift-collections) fail as the spec stands.

## Steps

**1. Multi-module BuildArgs.** Files: `BuildArgs.swift`, `BuildArgsTests.swift`.
- New `BuildArgs.module(sources:moduleName:swiftVersion:settings:importPaths:env:objectOut:moduleOut:)` returns `-c <srcs> -parse-as-library -module-name M -swift-version N -emit-module-path <dir>/M.swiftmodule -I <dep dirs>… -o M.o`, plus the shared `-target/-sdk/-resource-dir/-module-cache-path/-diagnostic-style/-enable-cross-import-overlays` flags.
- `frontend(…)` gains `importPaths: [String] = []`.
- `link(objects: [String], …)` replaces `link(object:)`; `object:` stays as a one-element wrapper.
- `BuildEnvironment` gains `compilerID`, a constant `ToolchainInfo.swiftVersion = "swiftlang-6.4.2.1.9"`. It is a cache-key input only.
- Failing tests first:
  - module args contain `-emit-module-path` and `-o` in one argv, with `-I` per dependency in order;
  - link puts every `.o` before `-lSystem`;
  - **with no packages, `frontend` and `link` argv are byte-identical to today's** (old projects build unchanged).
- Feasibility check on the Mac:
  - `xcrun swiftc -wmo -parse-as-library -emit-module -c A.swift -module-name A -### `;
  - confirm the driver passes `-emit-module-path` and `-o` to one `swift-frontend -c` call;
  - then run that argv directly on a two-module toy and `ld` both `.o` files.
- Verify: `$T BuildArgsTests`.

**2. Spike, measurable slice.** No UI, no network. TDD-exempt (spike/glue).
- Commit the fixture packages unpacked under `host/Resources/PackageFixtures/`:
  - `TallyKit`: tools 5.9, one target `TallyCore`;
  - `WordKit`: tools 6.0, targets `WordCore` and `WordKit`, where `WordKit` depends on `WordCore` and on the `TallyKit` product.
- In `host/Sources/BuildService.swift`, add a debug-only path behind the `-package-spike` launch arg:
  - compile `TallyCore` → `WordCore` → `WordKit` in that order with `BuildArgs.module`, writing into `Caches/PackageBuilds-<target>/spike/`;
  - compile a guest that does `import WordKit` and prints `WORDKIT-OK <summary>`;
  - link all four `.o` files.
- Each compile is its own `otc_frontend` call (warm builds already call it repeatedly, so re-entry is proven).
- Add `scripts/sim-package-spike.sh`. It builds, launches, asserts the marker in the guest's stdout, and logs:
  - each module's compile time, cold and warm;
  - link time and peak footprint.
- Record the numbers in `docs/history/RESULTS.md` as the GO/NO-GO gate. **Stop and report if the cold total is more than 2× today's cold app build or peak memory exceeds about 1.1 GB.**
- Verify: `scripts/sim-package-spike.sh`.

**3. tar.gz extractor.** Files: `Packages/GzipReader.swift`, `Packages/TarReader.swift`, `Packages/PackageArchive.swift`.
- **Gzip:**
  - parse the RFC 1952 header (magic, CM=8, the FEXTRA/FNAME/FCOMMENT/FHCRC flags);
  - stream raw deflate through `compression_stream` with `COMPRESSION_ZLIB` (it expects raw deflate);
  - check CRC32 (own table) and ISIZE;
  - reject trailing members.
- **Tar:**
  - read 512-byte blocks; check checksum, the `ustar\0` or GNU `ustar  ` magic, and octal sizes (reject base-256);
  - pax `x` records override path and size; skip the global pax `g` header;
  - GNU `L` long names are rejected;
  - accept typeflags `0`, `\0` and `5`;
  - symlink `2`, hard link `1`, device and FIFO types `3/4/6`, and anything else are never written;
  - strip the single top-level `<repo>-<tag>/` directory;
  - reject absolute paths, `..`, empty components and NUL.
- **Limits** (`PackageLimits`): 25 MB compressed (enforced in the fetch), 150 MB counted as decompressed bytes as they stream (a bomb stops mid-stream), 10,000 entries.
- **Output:** extract to `Caches/Packages/.tmp/<uuid>`, then rename atomically.
- Failing tests use archives built in the test by a small `TarBuilder` and gzip helper:
  - traversal, absolute path, symlink, hard link, device;
  - bomb (a small `.gz` that inflates past the cap);
  - 10,001 entries, bad checksum, bad CRC, pax long path.
- Add one `Fixtures/Packages/bsdtar-pax.tar.gz` made by macOS `tar` for real pax.
- Verify: `$T PackageArchiveTests`.

**4. Semver and requirements.** File: `Packages/SemanticVersion.swift`.
- `SemanticVersion` parses `1.2.3` and `v1.2.3` only. Prerelease and build metadata are rejected, so tags like `1.0.0-beta` and `release-1` are ignored.
- `VersionRequirement`:
  - `.exact`;
  - `.range(lower, upper)`, built from `from:`, `.upToNextMajor`, `.upToNextMinor`, `"a"..<"b"` and `"a"..."b"`;
  - parsed from the tool syntax `"1.2.3"` or `"from: 1.2.0"`.
- Tests:
  - filtering;
  - `from: "0.3.0"` gives `<1.0.0`, as in SwiftPM;
  - intersection and newest-satisfying selection.
- Verify: `$T SemanticVersionTests`.

**5. Static manifest parser.** Files: `Packages/ManifestLexer.swift`, `Packages/ManifestParser.swift`, `Packages/PackageManifest.swift`.
- The lexer handles comments, string literals (including multiline and raw), identifiers and punctuation.
- A recursive-descent parser reads `let|var package = Package(name:, platforms:?, products:, dependencies:, targets:, swiftLanguageModes/Versions:?)`.
- **Package dependencies:** `.package(url:, from:|exact:|_:range|.upToNextMajor…)`; `branch:` and `revision:` give the reject reason.
- **Targets:** `.target` with name, dependencies, path, exclude, sources and swiftSettings.
  - Dependencies may be a string, `.target(name:)`, `.byName(name:)` or `.product(name:package:)`, each with `condition: .when(platforms:)`.
  - swiftSettings may use `.define`, `.enableUpcomingFeature`, `.enableExperimentalFeature` or `.swiftLanguageMode`, each with `.when(platforms:/configuration:)` conditions evaluated for iOS debug.
  - `.unsafeFlags` and `.interoperabilityMode` are rejected.
- **Other target kinds:** `.testTarget` is ignored; `.executableTarget` is kept but never buildable; `.binaryTarget`, `.macro`, `.plugin` and `.systemLibrary` are recorded as kinds.
- **Unknown constructs fail with "Can't read this package's Package.swift":**
  - top-level `let`s other than string arrays (numerics' `excludedFilenames` is allowed);
  - `#if`, unless decision C;
  - computed calls.
- Picks `Package@swift-X.swift` by the highest X ≤ 6.4. A tools version above 6.4 is rejected with "needs a newer Swift".
- Language mode: tools ≥ 6.0 gives 6, otherwise 5 (open question 4).
- **Fixtures** in `Fixtures/Packages/manifests/`, vendored real manifests trimmed of comments, each under about 90 lines:
  - swift-algorithms;
  - swift-numerics;
  - swift-argument-parser, with its plugin and examples trimmed;
  - swift-collections 1.7.x as the "can't read" case;
  - siteline/SwiftUI-Introspect as the UI library (pure Swift; confirm it has no resources when vendoring);
  - hand-written reject cases for C, resources, binary, macro, branch and `#if`.
- Verify: `$T ManifestParserTests`.

**6. GitHub source and guarded fetch.** Files: `Packages/PackageURL.swift`, `Packages/GitHubPackageSource.swift`, `Assets/GuardedFetch.swift`.
- Pull the hop loop out of `AssetDownloader` (guard on every hop, peer check, timeout) into `GuardedFetch.fetch(url:maxBytes:to:)`. `AssetDownloader` keeps its API and its existing tests stay green.
- `PackageURL.normalize` accepts only `https://github.com/<owner>/<repo>[.git][/]`. The identity is lowercased `owner/repo`.
- Tags come from `https://api.github.com/repos/o/r/tags?per_page=100&page=N`, at most 3 pages, capped at 1 MB each. Each tag's commit SHA becomes the resolved commit.
- Archives come from `https://codeload.github.com/o/r/tar.gz/refs/tags/<tag>`.
- Tests use the existing `ScriptedFetcher` and fake resolver:
  - the URLs built;
  - non-GitHub rejected;
  - a redirect to a private IP refused;
  - the 25 MB cap;
  - a 403 rate limit becomes a clear error.
- Verify: `$T GitHubPackageSourceTests AssetDownloaderTests`.

**7. Package cache layout and validation.** Files: `Packages/PackageSourceStore.swift`, `Packages/PackageLicense.swift`, `Packages/TargetValidator.swift`.
- Layout: `Caches/Packages/<owner>/<repo>/<tag>/` holds the extracted tree plus a `.complete` marker written last. A missing marker means re-fetch.
- `TargetValidator` applies only to the closure of targets reachable from the requested products. It rejects, with a per-target reason:
  - `.c`, `.m`, `.mm`, `.cpp`, `.cc` or `.h` files, or an `include/` directory;
  - `resources:`, or implicit resources (`.xcassets`, `.xib`, `.storyboard`, `.xcdatamodeld`, `.metal`);
  - binary, macro, plugin and system targets;
  - executable targets.
- License: first non-empty line of LICENSE/LICENSE.md/COPYING. Apache, MIT, BSD and MPL are normalized to short names ("Apache 2.0"); anything else is trimmed to 40 characters.
- Verify: `$T PackageSourceStoreTests TargetValidatorTests PackageLicenseTests`.

**8. Resolver and Packages.resolved.** Files: `Packages/PackageResolver.swift`, `Packages/PackagesResolved.swift`.
- The resolver works from root requirements and an injected `ManifestProviding` (tag to manifest). For each package it picks the newest tag satisfying every requirement seen so far. A new requirement that invalidates a pick re-picks and re-walks, with a bounded number of passes and no backtracking.
- An empty intersection gives an error naming both requirers and ranges.
- More than 20 packages is an error.
- `Packages.resolved` is `{version:1, requirements:[{url, version}], pins:[{url, tag, commit?}]}`.
- Build reads pins only and never re-resolves. Remove drops unreachable pins without network.
- Tests: transitive resolution, conflict message, the cap, round-trip, and a missing file meaning no packages.
- Verify: `$T PackageResolverTests PackagesResolvedTests`.

**9. Build planner and BuildService integration.** Replaces the spike. Files: `Packages/ImportScanner.swift`, `Packages/PackageBuildPlan.swift`, `BuildService.swift`, `ModuleName`.
- `ImportScanner` reads imports from the app sources: `import X`, `@_implementationOnly`/`@preconcurrency import X`, `import struct X.Y`.
- Modules needed = imports ∩ the targets of library products in the pinned packages. When nothing is imported, nothing is compiled.
- The plan topo-sorts the target closure (cycle → error) into ordered steps with `{package, target, args, key, dir}`.
- **Cache key:** SHA-256 over identity, tag, target, `compilerID`, `sdkVersion`, triple, the flags argv, and the dependency keys, so a dependency change invalidates its dependents.
- Built modules go to `Caches/PackageBuilds-<target>/<key>/{M.swiftmodule, M.o, .complete}`, outside the per-build `work` directory that each build wipes.
- In `BuildService`, steps with a `.complete` marker are skipped; each other step runs `otc_frontend`. Progress `.package(name, i, n)` shows "Compiling <Package> (i of n)".
- A package's diagnostics are mapped to `<package>/<path>`, with status `.packageFailed(name)` and the message "<Package> failed to compile (not your code)".
- The app compile gets `-I` per module directory, and the link gets every `.o`.
- The `SourceDigest` salt adds the step keys only when packages exist.
- Package module names are added to `ModuleName.derive(reserved:)`.
- No `-dylib` or framework output, so Export is unaffected.
- Tests:
  - import scanning;
  - topo order and cycle;
  - key changes when tag, flags or a dependency key changes;
  - a cached step is skipped (fake runner);
  - no imports means a plan with no steps.
- Verify: `$T PackageBuildPlanTests ImportScannerTests BuildReuseTests`, then `scripts/sim-package-spike.sh` rewired to the real path.

**10. PackageManager façade.** File: `Packages/PackageManager.swift`.
- An actor with `add(url, version)`, `remove(name)`, `update()` and `list()` returning `[InstalledPackage {name, url, tag, license, products, usedProducts}]`.
- It reports progress phases: resolving, downloading X, checking.
- It uses the injected source and store.
- Tests: add success, add rejected (C target, with the reason), remove, and update picks a newer tag within the requirement.
- Verify: `$T PackageManagerTests`.

**11. Agent tools and prompt.** Files: `AgentTools.swift`, `AgentRunner+Tools.swift`, `AgentRunnerCaps.swift`, `ProjectToolExecutor.swift`, `AgentPrompt.swift`, `Fixtures/tool-specs-golden.txt`.
- Tools: `add_package(url, version?)` and `remove_package(name)`.
- New cap `maxPackageAdds = 5` per request; failed calls count, following the `readPage` cap pattern.
- `add_package` returns the name, tag, license, the import line, or the reject reason.
- `list_files` gains "Packages:" lines (`- swift-algorithms 1.2.1 (Apache 2.0), products: Algorithms`) or "Packages: (none)".
- Prompt section with the spec's three rules.
- Failing tests:
  - tool validation;
  - the cap message;
  - the list_files section;
  - prompt contains the rules;
  - golden schema updated.
- Verify: `$T ToolValidatorTests AgentPromptTests ProjectToolExecutorTests AgentRunnerPackageTests`.

**12. Records and feed.** Files: `AgentRunRecord.swift`, `AgentLogEntry.swift`, `AgentLogPresentation.swift`, `AgentRunFiles.swift`.
- `packages: [PackageRecord{url, tag, products}]?`, optional with no schema bump.
- Log kinds `addedPackage(name, tag, license)` and `compiledPackage(name, index, total, ms)`, with row text and progress-line text.
- Tests: the record round-trip decodes old JSON; the presentation strings.
- Verify: `$T AgentRunRecordTests AgentLogPresentationTests`.

**13. Packages sheet.** UI, TDD-exempt; logic is in step 10.
- Files: `host/Sources/UI/PackagesSheet.swift`, `AddPackageForm.swift`, and the `ProjectView.swift` ⋯ menu entry.
- Pattern: the `AssetsPresentation` modifier, locked by `isLocked = chat.isEditorLocked`, with a refresh on unlock.
- Contents:
  - a list with name, version, license and used products;
  - swipe to delete;
  - toolbar **Add Package** and **Update**;
  - the form takes a URL, an optional version, a progress line and an error text.
- The Export branch also edits the ⋯ menu: rebase before this step.
- Verify: `APP`.

**14. Demo scenes.** UI, TDD-exempt.
- `UIDemo.swift` gets scenes `packages-empty`, `packages-list`, `packages-adding` and `packages-error`, seeded from a fake `PackageManager`.
- `scripts/sim-packages-screens.sh` shoots each in light, dark and AX5 (`content_size accessibility-extra-extra-extra-large`) into `work/dist/screens/packages-*.png`.
- Verify: that script, then inspect the 12 PNGs.

**15. E2E.**
- Add `scripts/make-package-fixtures.sh`. It tars `PackageFixtures` into `host/Resources/E2E/Packages/`:
  - `WordKit-1.0.0`;
  - `TallyKit-1.0.0`, `-1.1.0` and `-2.0.0`, where WordKit requires `from: "1.0.0"` and the resolver must pick 1.1.0.
- Use `--format pax --no-xattrs` and a `<repo>-<tag>/` root.
- `StubPackageFetcher: AssetFetching` serves the tags JSON and the codeload URLs from the bundle and is wired in `AgentE2E.swift` under `-agent-e2e`.
- `Script.steps` adds the following steps:
  - `add_package("https://github.com/appwright-fixtures/WordKit", "from: 1.0.0")`;
  - write a view that prints `WORDKIT-OK`;
  - `build`, then `run`.
- `AgentE2EVerdict` checks:
  - the record has `packages`;
  - both `compiledPackage` entries are present;
  - TallyKit pinned at 1.1.0;
  - the run output contains the marker.
- A second build must be compile-skipped or compile only the app.
- Verify: `scripts/sim-agent-e2e.sh`; the test is `AgentE2EVerdictTests` first.

**16. Integration gate.**
- Full `swift test` (check load; run with `heavy` if slow), `APP`, all sim scripts above, and a fresh-context review of `main...HEAD`.
- Then add Evan's batched device checklist to `work/dist/`.

## Risks and open questions
1. **A (blocks swift-algorithms).** Allow header-only C targets: an `include/` directory with a `.c` file that only `#include`s.
   - Generate a `module.modulemap`, pass `-Xcc -fmodule-map-file=… -Xcc -I…`, and let ClangImporter emit the static inlines into the Swift `.o`. No C compiler is needed.
   - RealModule also needs `-enable-experimental-feature BuiltinModule` (handled by step 5's swiftSettings).
   - Recommend yes, as a spec amendment. Otherwise change the device prompt away from swift-algorithms.
2. **B.** swift-collections can't be read statically. Options:
   - accept it, and swap the device prompt to a package with a plain manifest (e.g. swift-numerics' `ComplexModule` after A, or SwiftUI-Introspect);
   - or pin an older collections tag (1.0.x had a plain manifest; I haven't checked that);
   - or add SwiftParser (+~5–10 MB) for a richer static read, still without evaluating anything.

   Recommend accepting and swapping the prompt.
3. **C.** Drop `#if os(macOS|Linux|Windows|Android)` blocks after `package`, since they're false on iOS; fail any other `#if`. Recommend yes. argument-parser is otherwise readable.
4. **Swift 6 language mode.** The spec takes the mode from the tools version only. Many 6.x manifests set `swiftLanguageModes: [.v5]` or a per-target `.swiftLanguageMode(.v5)`; ignoring that makes packages that are fine fail with strict-concurrency errors. Recommend honoring both (the parser reads them in step 5).
5. **Frontend compatibility.** The on-device frontend is 6.4.2. Tools versions above 6.4 are rejected (swift-collections main is already 6.4).
   - `.swiftmodule` is only valid for the exact compiler: `compilerID` must change with every toolchain bump, or the cache serves stale modules. Add a unit test that `compilerID` matches the vendored toolchain's version file if one exists.
6. **Cost.** Each module compile reloads the SDK and stdlib interfaces from the module cache. Step 2 measures this. Fallback: prebuilt curated packages (out of scope; revisit only if this is too slow).
7. **Spec interpretations to confirm:**
   - rejection applies to the product's target closure only, otherwise argument-parser fails on its plugins;
   - symlink and device entries are skipped rather than failing the whole archive, and the build fails only if a needed source is missing;
   - modules are compiled only for products the app imports.
8. **The unauthenticated GitHub API allows 60 requests an hour per IP.** One add costs 1–3 tag pages per package, so a 20-package graph can hit 403. The error says so; no token (out of scope).
9. **lld re-run limit** (`otc_link_can_run_again`). The link is still one call per build, so no change. Confirm in step 2.
10. **Merge conflict risk.** The Export branch also edits the ⋯ menu in `ProjectView.swift` and `BuildService`. Land Export first or rebase at step 13.

## Resolved (Evan and orchestrator, 2026-12-06)
- **A, Evan:** allow header-only C shim targets. These are targets with an `include/` directory whose `.c` files contain only `#include` lines and comments. Generate a modulemap and pass it through `-Xcc`; no C compiler is involved. Every other C, C++ or ObjC target is still rejected. The spec is amended to match.
- **B:** swift-collections 1.7.x stays unreadable ("Can't read this package's Package.swift"). Evan's device test uses swift-algorithms and SwiftUI-Introspect instead.
- **C:** drop trailing `#if os(macOS|Linux|Windows|Android)` blocks; any other `#if` fails.
- **4:** honor `swiftLanguageModes` and per-target `.swiftLanguageMode`.
- **7:** confirmed: validate and compile only the target closure of the products the app imports. Skip symlink and device entries in the archive, and fail only if a needed source is missing.
- **10:** start after Export to SideStore merges to main, and run step 2 (the spike) as the GO/NO-GO gate before any UI.
