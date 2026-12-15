# SDK index verify: compile with the app's own compiler

Status: draft, 2026-12-14. Pulled forward from the toolchain-bump follow-up (spec C) on Evan's
call.

## Why

Verify (`build_verify.sh` → `sdk-e2e.sh`/`dryrun.sh`) compiles the samples with the runner's
Xcode `swift-frontend`, not the compiler the app ships. The toolchain pre-check therefore makes
any SDK built by a newer swiftlang a draft "(needs toolchain bump)", even when the app could use
it. The 27.3 RC1 dry run (SDK built by swiftlang-6.4.4.3.15) passed verify on Xcode 27.2's
swiftlang-6.4.2.1.9, the same version as the app's `ToolchainInfo.swiftVersion`. So the app's
compiler probably handles 27.3, and verify should prove that with the app's own compiler.

## Design

**Artifact.** A "frontend kit" tarball holds everything verify needs to compile like the app:
- the macOS host build of the app's compiler (`work/build/host/swift-macosx-arm64/bin/swift-frontend`,
  from the same `swift-6.4.2-RELEASE` build as the iOS toolchain) plus any dylibs it loads
  outside the OS (checked with `otool -L`);
- the app's resource dir, the same one `make-resource-dir.sh` puts in the IPA;
- the macOS (un-retagged) copies of the macro plugins and swift-syntax host dylibs, the set
  `retag-plugins.sh` ships, taken from the Xcode the app's plugins came from.

`scripts/sdk-index/package_frontend.sh` builds it on the build host. It's uploaded as a release
asset on the private repo `blackpaw-studio/appwright-sdk-index`, tag `frontend-<swiftVersion>`.
The private repo keeps CI tooling out of the public release page.

**Pin.** `scripts/sdk-index/frontend.json` in the public repo holds `{swiftVersion, tag, asset,
sha256, bytes}`. A unit test fails if `swiftVersion` differs from `ToolchainInfo.swiftVersion`
in `BuildArgs.swift`, so a toolchain bump can't forget the kit.

**CI.** A workflow step downloads the asset with the job's `github.token` (`gh release download`),
checks the sha256 against `frontend.json`, and unpacks it to `$RUNNER_TEMP/frontend-kit`. Verify
then runs with `FRONTEND`, `RESDIR` and the plugin path pointing into the kit. If the asset is
missing or the hash doesn't match, verify counts as failed for the toolchain decision below
(fail closed), with a clear line in the PR body.

**Toolchain decision** (replaces the current rule):

| SDK compiler vs app | verify with app compiler | PR |
|---|---|---|
| same or older | pass | ready |
| newer | pass | ready. The body says "Built by swiftlang-A; verified with the app's compiler swiftlang-B." |
| any | fail | draft. Titled "(needs toolchain bump)" when the SDK compiler is newer, else the normal verify-failed draft. |
| unknown | any | draft, as today (fail closed) |

The runner's Xcode is still used for the parts of verify that need it (e.g. linking, if
`dryrun.sh` links with Xcode's `ld`). Only the Swift compile uses the kit.

## Out of scope

- Rebuilding the toolchain (spec C, Swift 6.4.4).
- Running the iOS app's compiler on a device in CI.
- Automating kit rebuilds. Kits are produced by hand when the toolchain changes; the pin test
  forces it.

## Setup (needs Evan's approval before running)

1. Run `scripts/sdk-index/package_frontend.sh` on Dionysus, from the existing 6.4.2 host build.
2. `gh release create frontend-swiftlang-6.4.2.1.9 <tarball> -R blackpaw-studio/appwright-sdk-index`.
3. Commit `frontend.json` with the asset's sha256.

## Testing

- Unit tests: the `frontend.json` pin test; the toolchain decision table (all rows); the
  missing-kit and hash-mismatch paths fail closed.
- `package_frontend.sh`: check that the tarball's frontend reports `swiftlang-6.4.2.1.9` and
  compiles the `app` and `macros` samples locally against the 27.2 slice via `FRONTEND=`/`RESDIR=`.
- Acceptance: a 27.3 RC dry run on Ghast verifies with the kit, and its PR is ready (not a
  draft), with the "verified with the app's compiler" line. A 27.2 dry run still reproduces.
