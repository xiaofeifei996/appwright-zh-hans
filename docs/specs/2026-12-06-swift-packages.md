# Swift packages for built apps

Owner: Evan. Created 2026-12-06. Evan asked "can we support swift packages?" and chose:
- real support for pure-Swift packages (A);
- the agent adds them, with a manual Add button as well (B).

## Goal
A built app can `import` a third-party Swift package, for example Algorithms, Collections or a small UI library. The agent adds a package by URL, Appwright resolves and compiles it on the phone, and the result is cached and linked into the app.

## Today (explore pass)
- `BuildArgs` runs one whole-module frontend call over all project files (`-c … -module-name X -Onone -parse-as-library`), followed by a single lld link (`-lSystem`, clang_rt, `/usr/lib/swift`). There is no `-emit-module`, no `-I` and no multi-object link.
- `BuildReuse` skips the compile only when the source digest is identical. A cold build is about 21 s and peaks around 900 MB on the device, mostly SDK interface rebuilding. A warm compile takes 0.3–0.6 s.
- `AssetDownloader` and `AssetURLGuard` give guarded HTTPS fetches (public only, every redirect hop checked, peer check), capped at 10 MB a file.
- Macros come only from Apple's re-tagged plugin dylibs. A third-party macro plugin can't be built on the device. There is no C compiler entry point, and `posix_spawn` is blocked.

## Design
1. **Scope:** GitHub-hosted packages (`https://github.com/<owner>/<repo>`) whose targets are pure Swift. The following are rejected with a clear reason the agent and the user both see:
   - C, C++ or ObjC sources, or a `publicHeadersPath`. The exception is header-only C shim targets (amended 2026-12-06, Evan): their `.c` files contain only `#include` lines, so they are imported through a generated modulemap with no C compile. swift-numerics' `_NumericsShims` is the motivating case;
   - `resources:`;
   - `.binaryTarget`;
   - `.macro` and plugin targets;
   - system library targets;
   - `branch:` or `revision:` requirements.
2. **Adding a package.**
   - **The agent's tool:** `add_package(url, version?)`. `version` takes `"1.2.3"` (exact) or `"from: 1.2.0"`, the same as SwiftPM's up-to-next-major. With no version, the newest release tag is used.
   - **The manual route:** project ⋯ → **Packages** lists each package's name, version, license (taken from the LICENSE file's first line, e.g. "Apache 2.0"), and which products the app uses. Swipe to remove a package. **Add Package** takes a pasted URL and an optional version, then resolves and shows progress or an error.
   - The sheet is locked while the agent runs, like Assets. The agent also gets `remove_package(name)`, and `list_files` gains a "Packages:" section.
3. **Resolution.**
   - Tags are fetched from GitHub's tags API, unauthenticated, and only plain semver tags (with or without a `v` prefix) are considered.
   - Dependencies are resolved transitively: each package uses the newest tag that satisfies every requirement on it. A conflict is reported as an error naming both requirements.
   - At most 20 packages per project.
   - The result is pinned in `<project>/Packages.resolved` (JSON: url, tag, commit if known). A rebuild never re-resolves. Only add, remove or an explicit "Update" in the sheet does.
4. **Fetch and extract.**
   - Each tag's source archive comes through the guarded downloader with its own caps: 25 MB compressed, 150 MB extracted, and 10,000 entries.
   - Extraction rejects absolute paths, `..`, symlinks and hard links, and device files.
   - Sources are stored once per device in `Caches/Packages/<owner>/<repo>/<tag>/`, shared across projects. Clearing caches only costs a re-download.
5. **Manifest.**
   - `Package.swift` is parsed statically, never run. The parser reads `swift-tools-version`, products, targets (name, path, sources, exclude and dependencies), and `.package(url:…)` requirements.
   - A manifest it can't understand (computed arrays, `#if`, variables used for targets) fails with "Can't read this package's Package.swift". That is an accepted limit.
   - Test targets are ignored.
6. **Building.**
   - Each needed library target is compiled as its own module, with `-emit-module` and an `.o`, in dependency order. Its language mode comes from the tools version (`-swift-version 5` or `6`).
   - The app compile adds `-I` for the modules it imports, and the link takes every `.o`. Everything is linked statically into the executable, so Export to SideStore works unchanged.
   - Compiled modules are cached, keyed by package, tag, target, compiler and SDK versions, and flags. An unchanged package costs nothing on later builds.
   - The feed shows "Compiling <Package> (2 of 5)". A compile error in a package is reported against the package, not the user's code.
7. **Prompt.**
   - Prefer Apple frameworks. Use a package only when it adds real value.
   - Only pure-Swift GitHub packages work.
   - Name the packages you added and their licenses in your summary.
8. **Records:** agent.json gains `packages: [{url, tag, products}]`. The feed gets the log kinds `addedPackage` and `compiledPackage`.

## Out of scope
- Non-GitHub hosts.
- C/ObjC targets, resources and `Bundle.module`.
- Binary targets, macros and plugins.
- Private repos and auth tokens.
- `branch:` pins.
- Package.swift evaluation.
- Prebuilt curated packages: revisit only if compiling on the device is too slow.

## Verification
- **Unit tests** (offline, against fixtures):
  - the manifest parser over vendored copies of real manifests (swift-algorithms, swift-collections, swift-numerics, swift-argument-parser, and one small UI library), plus the reject cases;
  - semver tag filtering and resolution, including conflicts;
  - extractor limits: traversal, symlink, bomb and entry count;
  - build args for multi-module compile and link;
  - cache keys;
  - `Packages.resolved` round-trip;
  - tool and prompt wiring;
  - limits;
  - old projects (no `Packages.resolved`) build unchanged.
- **Simulator:**
  - `-ui-demo` scenes for the Packages sheet: empty, list, adding and error, each in light, dark and AX5;
  - a scripted agent e2e adds a fixture package through an injected fetcher (a multi-target pure-Swift fixture with a dependency), builds, runs, and checks the app's output uses it.
- **Device (Evan), batched:**
  - ask for "a word frequency app using swift-algorithms" and for something using SwiftUI-Introspect. swift-collections 1.7.x's manifest is computed, so it is expected to be refused;
  - note the first-build time and that the second build is fast;
  - try adding a package that has C code, and check it's refused with a clear reason.
