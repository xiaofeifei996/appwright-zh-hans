# Step 1 — Mac dry run (Xcode 27.2 toolchain, swiftlang-6.4.2.1.9)

Minimal explicit frontend argv + direct `ld` call, against the traced SDK
slices, resource dir = Xcode's `clang/21/include` only (no prebuilt module
cache). Commands: `*.frontend.cmd`, `*.link.cmd` (`scripts/dryrun.sh`).
Raw numbers: `metrics.jsonl` (`/usr/bin/time -l`).

**Caveat:** Dionysus load average was 100–390 during these runs (concurrent
LLVM/Swift builds), so cold wall times are inflated 3–10×; warm times and
memory are representative.

| run | frontend ms | frontend peak footprint | ld ms | ld footprint | module cache |
|---|---|---|---|---|---|
| ios hello cold | 89 283 | 821 MB (maxrss 1.12 GB) | 148 | 28 MB | 16 MB |
| ios app cold | 211 664 | 822 MB (maxrss 1.16 GB) | 446 | 223 MB | 174 MB |
| sim hello cold | 97 259 | 821 MB | 129 | 28 MB | 16 MB |
| sim app cold | 184 552 | 820 MB | 829 | 222 MB | 170 MB |
| ios hello warm | 171 | 12 MB (maxrss 61 MB) | 146 | 29 MB | — |
| ios app warm | 970 | 58 MB (maxrss 149 MB) | 692 | 224 MB | — |
| sim hello warm | 190 | 12 MB | 129 | 28 MB | — |
| sim app warm | 966 | 58 MB | 630 | 220 MB | — |

Cold cost is rebuilding Swift/SwiftUI/Foundation/UIKit… from `.swiftinterface`
(+ clang pcms) into the module cache; a prebuilt/explicit module cache removes it.
(ld64 is the Apple linker here; lld numbers come from step 4.)

## SDK slice (traced, closed-loop verified with an empty cache)
`scripts/make-sdk-slice.py`: union of Swift `.d` deps, loaded-module trace,
`ld -t`, every clang pcm's exact input list (`clang -cc1 -module-file-info`),
plus top-level `usr/include/*.modulemap` and every header those module maps
declare (clang requires them to exist).

| slice | apparent size | files |
|---|---|---|
| iphoneos | 53.1 MB | 2102 |
| iphonesimulator | 52.6 MB | 2134 |

Content: 43 arm64e `.swiftinterface`s (~9.5 MB; Swift 2.4, SwiftUI 1.9,
SwiftUICore 1.4, Foundation 1.3 MB), 61 `.tbd` (~24 MB, link inputs), ~1.9k
headers + module maps/apinotes. File list: `slice-files-iphoneos.txt`.
Resource dir used: `clang/include` (builtin headers, 250 files, 15 MB unpruned)
+ `libclang_rt.ios.a` / `libclang_rt.iossim.a` for the link. Swift shims come
from the SDK (`usr/lib/swift/shims`).

## Output verification
All four outputs: `Mach-O 64-bit executable arm64`, MH_EXECUTE with LC_MAIN;
LC_BUILD_VERSION platform 2 (IOS) / 7 (IOSSIMULATOR), minos 17.0, sdk 27.2;
`otool -L` and `nm -u` identical to the full-SDK Xcode reference build.
`simctl spawn <iOS 27.2 sim> sim-hello/hello` → `hello from on-device swift`.

## Findings
- SDK 27.2's SwiftUI `@State` is a macro (see `notes/research.md`);
  `samples/app.swift` uses the `State` type directly.
- Interfaces are `arm64e-apple-ios.swiftinterface` (the SDK ships arm64e and
  arm64e.x1 only); an arm64 compile loads them fine.

## Slice producer (`scripts/build-slice.sh`)
`scripts/build-slice.sh` is the reproducible producer (it replaces `trace-all.sh`): it traces every sample
for `ios` and `sim`, builds one slice per SDK with `make-sdk-slice.py`, reports sizes with
`slice-sizes.py` (baseline `slice-sizes.json`), then runs a closure check (compile + link every sample
against the slice alone, plus `check-autolink.py`).
Reproduction check (2026-12-04, Xcode 27.2): rebuilding from `hello app macros` gives a slice that is
byte-identical to the one produced earlier (`diff -r` empty; iphoneos 2106 files / 55.85 MB,
iphonesimulator 2138 files / 55.28 MB), so the baseline in `slice-sizes.json` is that slice.
The macros sample needs the iPhoneOS platform's host macro plugins (`dryrun.sh` passes `-plugin-path`).

## More frameworks (2026-12-04): slice growth
`samples/frameworks.swift` (AVFoundation, AVKit, Vision, CoreML, MapKit, PhotosUI, Speech) and `samples/fwprobe.swift`
(adds AVCaptureSession, CLLocationManager, AVSpeechSynthesizer, Photos) are traced by `build-slice.sh`.

| slice | files before | files now | MB before | MB now | delta |
|---|---|---|---|---|---|
| iphoneos | 2106 | 2930 | 55.85 | 80.29 | +24.44 MB |
| iphonesimulator | 2138 | 2954 | 55.28 | 79.54 | +24.26 MB |

Under the 40 MB budget, so no framework is dropped and no per-framework omit runs were made. The table is bytes by owner (a
framework's own tbd, headers and interface plus its `libswift<X>` overlay tbd); several rows are dependencies the seven
frameworks pull in (Network, Accelerate, CloudKit, AudioToolbox, ...), not frameworks the guest asked for.

| group (new in the slice) | iphoneos MB | iphonesimulator MB |
|---|---|---|
| Network | 6.22 | 6.22 |
| Accelerate | 5.97 | 5.97 |
| AVFoundation | 3.18 | 3.17 |
| Vision | 1.47 | 1.46 |
| CloudKit | 1.38 | 1.38 |
| AudioToolbox | 1.22 | 1.22 |
| CoreML | 0.56 | 0.56 |
| AVFAudio | 0.55 | 0.55 |
| VideoToolbox | 0.52 | 0.50 |
| MediaToolbox | 0.45 | 0.41 |
| Speech | 0.43 | 0.43 |
| ExtensionFoundation | 0.37 | 0.37 |
| CoreMIDI | 0.32 | 0.32 |
| MapKit | 0.31 | 0.31 |
| Synchronization | 0.26 | 0.26 |
| PhotosUI | 0.24 | 0.24 |
| Photos | 0.22 | 0.22 |
| AVKit | 0.21 | 0.21 |
| _MapKit_SwiftUI | 0.16 | 0.16 |
| TipKit | 0.15 | 0.15 |
| LightweightCodeRequirements | 0.10 | n/a |
| Distributed | 0.05 | 0.05 |
| _PhotosUI_SwiftUI | 0.05 | 0.05 |
| AVRouting | 0.04 | 0.04 |
| GeoToolbox | 0.01 | 0.01 |
| Compression | 0.01 | 0.01 |
| _AVKit_SwiftUI | 0.01 | 0.01 |

Slice-closure result: every sample (hello app macros frameworks fwprobe) compiles and links against the slice alone for both
targets (`build-slice.sh`, closure step), and `check-autolink.py` resolves every `-l`/`-framework` autolink entry the full
SDK can resolve. `make-sdk-slice.py` gained one closure rule: each traced module's `X.swiftcrossimport/` is copied. Without it
the compile fails with `cannot find 'VideoPlayer' / 'Map' / 'PhotosPicker' in scope` (checked by deleting those dirs from the slice).

Cross-import overlays: `make-sdk-slice.py` copies an overlay file only when the overlay module it declares is itself in the
slice (an overlay file whose `_X_Y` module is missing turns a working `import X; import Y` into "no such module" once the
frontend runs with `-enable-cross-import-overlays`; the unfiltered rule broke SwiftData+CoreData, CoreMotion+SwiftUI,
DataDetection+SwiftUI and CoreData+CloudKit). `check-overlay-pairs.py`, run by `build-slice.sh` for both SDKs, type-checks
`import X; import Y` for every overlay pair left in the slice with the flag on: iphoneos 8 ok, iphonesimulator 6 ok, none skipped.
`samples/crossimports.swift` (SwiftData+CoreData, CoreMotion+SwiftUI, DataDetection+SwiftUI) is traced and closure-checked.
