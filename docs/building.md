# Building Appwright from source

This is the complete recipe, from a fresh clone to an installable IPA. Appwright links the Swift compiler and lld into the app, so the build has a long first stage (the toolchain) and a short last one (the app).

Everything the app build needs sits under `work/` (gitignored). The scripts create it.

## What the app build needs

`host/project.yml` and `scripts/bundle-resources.sh` read these inputs. Each has one producer:

| Input | Produced by | Needed for |
| --- | --- | --- |
| `work/dist/ToolchainKit.xcframework` (with `ToolchainKit-headers` inside it) | `scripts/package-toolchain.sh` | Every build. The `ios` slice for a device IPA, the `iossim` slice for the simulator. |
| `work/dist/resource-dir/` | `scripts/make-resource-dir.sh` | Every build. `clang/include` and `libclang_rt.ios.a`; `libclang_rt.iossim.a` for the simulator. |
| `work/dist/macro-plugins/ios` (`sim`) | `scripts/retag-plugins.sh ios` (`sim`) | Every build, for its own platform. |
| `vendor/LiveContainer/Dependencies/OpenSSL.xcframework` | `scripts/fetch-lc-deps.sh` | Every build. `build-device-ipa.sh` runs it for you. |
| `work/dist/slice/iphoneos`, `slice/iphonesimulator` | `scripts/build-slice.sh` | Simulator builds only. A device IPA ships no SDK: the app downloads it from Apple on first run, using the index committed at `scripts/sdk-index/iphoneos-27.2.json`. |
| `host/OnDeviceSwift.xcodeproj` | `xcodegen generate` in `host/` | Every build. |

The toolchain inputs come from two sources that are not in this repository: Apple's Xcode (for `swiftc`, the SDKs, the macro plugins and `libclang_rt`) and the Swift and LLVM sources from swiftlang.

## Prerequisites

- A Mac with Xcode 27.2 (build 27B52), selected with `xcode-select -s`. The scripts read the SDK version, the clang runtime and the macro plugins from it, and `scripts/sdk-index/iphoneos-27.2.json` is for its iOS 27.2 SDK. The iOS Simulator runtime is needed only for simulator builds.
- [CMake](https://cmake.org) 4.0 or later, [Ninja](https://ninja-build.org), [XcodeGen](https://github.com/yonaskolb/XcodeGen), Python 3, git, curl and rsync. Developed with CMake 4.0.1 and Ninja 1.13.2; the scripts set `CMAKE_POLICY_VERSION_MINIMUM=3.5` for CMake 4.
- Network access: GitHub (the sources, and Swift packages that Xcode resolves) and `github.com/krzyzanowskim/OpenSSL` (a pinned release; the script checks its sha256).
- Disk: allow 60 GB free. On the development machine the Swift and LLVM sources take 11 GB and `work/build` took 19 GB, and `ToolchainKit.xcframework` is 711 MB.
- Time: the toolchain build is the long part. On a busy 14-core machine, the host build took about 75 minutes, the iOS LLVM build 53 to 56 minutes per variant, and the iOS Swift build 23 to 53 minutes per variant. Later app builds are fast.
- If a `heavy` command is on your `PATH`, `build-device-ipa.sh` runs the archive through it. Nothing else needs it.

## 1. Get the Swift and LLVM sources

Appwright builds Swift and LLVM at `swift-6.4.2-RELEASE`, the open-source twin of Xcode 27.2's compiler (swift `83eb124`, llvm-project `fb5f84d`).

```sh
git clone https://github.com/blackpaw-studio/appwright.git
cd appwright
mkdir -p work/src && cd work/src
git clone --branch swift-6.4.2-RELEASE https://github.com/swiftlang/swift.git
swift/utils/update-checkout --clone --tag swift-6.4.2-RELEASE
cd ../..
```

`update-checkout` clones the other repositories next to `swift/`, which is where the build scripts look (`work/src/llvm-project`, `cmark`, `swift-syntax`, `swift-corelibs-libdispatch`, `swift-experimental-string-processing`). It clones about 53 repositories; only those five and `swift` are used. A few repositories have no `swift-6.4.2-RELEASE` tag and are updated to their branch instead; none of the six used ones are affected. The checkout used for the released builds had these commits:

| Repository | Commit |
| --- | --- |
| `swift` | `83eb12448e4` (`swift-6.4.2-RELEASE`) |
| `llvm-project` | `fb5f84d903a3` (`swift-6.4.2-RELEASE`) |
| `swift-corelibs-libdispatch` | `2017c8a` (`swift-6.4.2-RELEASE`) |
| `cmark` | `924936d0` (`swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-09-15-a`) |
| `swift-syntax` | `050f1a346` (`swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-11-19-a`) |
| `swift-experimental-string-processing` | `7581e7b` (`swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-10-23-a`) |

## 2. Apply the two patches

```sh
git -C work/src/swift apply "$PWD/patches/swift-0001-compiler-swiftsyntax-static-option.patch"
git -C work/src/llvm-project apply "$PWD/patches/llvm-0001-lld-macho-remove-platform-killswitch.patch"
```

- `swift-0001` makes the compiler's swift-syntax buildable as static libraries, so it can be linked into the app.
- `llvm-0001` removes swiftlang's downstream check that makes lld refuse to link for real Apple platforms.

Apply them before step 3. `notes/patch-tally.md` explains both.

## 3. Build the toolchain

```sh
scripts/build-host.sh              # macOS tools: tablegens and the Swift-in-Swift bootstrap
scripts/build-ios.sh ios           # LLVM, clang headers, lld, cmark, swift-frontend for iPhone
scripts/build-ios.sh iossim        # the same for the simulator (skip for a device-only build)
scripts/package-toolchain.sh ios iossim
```

- `build-host.sh` writes `work/build/host/{llvm,swift,cmark}-macosx-arm64`. `build-ios.sh` reuses its tablegens and native tools, so run it first.
- `build-ios.sh <variant>` builds static libraries and writes `work/build/<variant>/{llvm,cmark,swift}`. Set `JOBS_N` to change the job count (default 8).
- `package-toolchain.sh` merges the static libraries of the final `swift-frontend` and `lld` links with `host/Toolchain/ToolchainShim.cpp` into one library per variant, and writes `work/dist/ToolchainKit.xcframework` and `work/dist/ToolchainKit-headers`. Pass only the variants you built.

## 4. Assemble the resource directory

```sh
scripts/make-resource-dir.sh
```

This copies clang's builtin headers from `work/build/ios/llvm/lib/clang/21/include` and the `libclang_rt.ios.a` and `libclang_rt.iossim.a` runtimes from Xcode's toolchain into `work/dist/resource-dir`. It needs step 3's `ios` LLVM build.

## 5. Re-tag Apple's macro plugins

```sh
scripts/retag-plugins.sh ios
scripts/retag-plugins.sh sim       # simulator builds only
```

This copies the macro plugins from Xcode 27.2 (`@Observable`, `#Preview` and the others), their dylib closure and Apple's in-process plugin server, re-tags them for iOS, and adds the one-function shim built from `host/MacroCompat/MacroOSCompat.c`. The output is `work/dist/macro-plugins/<ios|sim>`. It needs only Xcode.

## 6. Fetch OpenSSL for the signing code

```sh
scripts/fetch-lc-deps.sh
```

This downloads LiveContainer's OpenSSL.xcframework into `vendor/LiveContainer/Dependencies/` and checks the pinned sha256. `build-device-ipa.sh` runs it too; run it yourself before an Xcode or simulator build.

## 7a. Build a device IPA

```sh
scripts/build-device-ipa.sh s1
```

The script runs `xcodegen generate`, archives the Release build unsigned, and packages `work/dist/Appwright-s1.ipa` signed ad hoc. The tag `sN` sets the version to `0.N` and the build number to `N` on the app and every extension. Install the IPA with SideStore or AltStore Classic, which re-sign it with your certificate.

`host/project.yml` sets `SIGNING_TEAM_ID` to the maintainer's Apple team, which only matters for background agent runs on that team's install. Change it to your own team ID if you want them on yours.

## 7b. Build for the simulator

Also run `scripts/build-slice.sh` once. It compiles every sample in `samples/` with Xcode's own toolchain, records which SDK files each needs, and writes the two slices to `work/dist/slice/`. It then checks that the samples build against the slices alone, which uses the resource directory from step 4.

```sh
scripts/build-slice.sh
cd host && xcodegen generate
xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath ../work/build/dd build
```

`scripts/sim-*.sh` then install and drive the app. They read the simulator's UDID from `work/sim-udid`; create it with `xcrun simctl create appwright com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2 > work/sim-udid`.

## Tests

```sh
python3 -I -m unittest discover -s scripts/sideload/tests    # source.json generator
cd host/EditRunKit && swift test                             # app logic
```

## Checked by reading and by comparison, not by a fresh build

A full rebuild from a fresh clone was not run for this document. What was checked:

- Each script's inputs and outputs, by reading it, and that the files `bundle-resources.sh` and `project.yml` read are the ones above.
- `patches/*.patch` reverse-apply cleanly to the source trees used for the release builds, so they describe exactly the local edits.
- `scripts/make-resource-dir.sh` reproduces the release build's `work/dist/resource-dir` byte for byte.
- The commits in step 1 are read from that same source checkout.

Not confirmed:

- The exact `update-checkout` run from a fresh `git clone` of `swift` alone. The release builds were made from a checkout that `update-checkout` produced this way, and its log shows `swift` already present, but the run was not repeated.
- That a device IPA needs no SDK slice. This follows from `bundle-resources.sh`, which removes `SDK/iphoneos` for device builds, and from `build-device-ipa.sh`, which rejects an IPA that contains it. A slice-less device build was not run.
- That a device build works with only the `ios` slice in `ToolchainKit.xcframework`. `build-device-ipa.sh` says it needs one.
- The build times and sizes above, which come from `notes/sizes-and-builds.md` and were measured on a contended machine.
- `swift test` in `host/EditRunKit` and the simulator `xcodebuild` line above, which were not run for this document. The scene screenshots in `site/screenshots/` were built with the same `xcodebuild` command and a simulator created as above.
- Xcode versions other than 27.2.
