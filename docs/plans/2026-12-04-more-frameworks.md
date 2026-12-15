# Plan: more Apple frameworks for guest apps

Spec (source of truth): `docs/specs/2026-12-04-more-frameworks.md`. Save this plan as `docs/plans/2026-12-04-more-frameworks.md`.
Paths: `ERK = host/EditRunKit/Sources/EditRunKit`, `ERKT = host/EditRunKit/Tests/EditRunKitTests`, slice output `work/dist/slice/{iphoneos,iphonesimulator}`.

## Findings that shape the design
1. **A trace compiles and links but never runs anything.** `dryrun.sh` runs `-frontend -c` and then a direct `ld` (`:50-60,73`). It records the `.d` files, the loaded-module trace, `ld -t` output and the `.pcm` inputs. So sample code only has to compile and link. Real APIs go inside function bodies that are never called, built `-Onone` like the device build, so the object still references their symbols and the linker pulls in each `.tbd`. Nothing needs hardware or permissions.
2. **The slice can't be rebuilt from the repo as it stands.** `trace-all.sh:8` hardcodes `hello app`, and no script calls `make-sdk-slice.py`, so the command that produced the current slice was never recorded. Step 1 fixes that first, so the size delta compares like with like.
3. **Cross-import overlays are the likely gap.** `VideoPlayer`, `Map` and `PhotosPicker` live in `_AVKit_SwiftUI`, `_MapKit_SwiftUI` and `_PhotosUI_SwiftUI`. The compiler finds those overlays through `X.framework/Modules/X.swiftcrossimport/SwiftUI.swiftoverlay`, and that YAML file probably isn't in the `.d` file or the loaded-module trace. If the slice drops it, the dry run still passes on the full SDK, but on the device `VideoPlayer` fails with "cannot find in scope". `make-sdk-slice.py` gets one new closure rule for this. Apart from that, no hardcoded per-framework lists:
   - Swift runtime overlays (`libswiftAVFoundation` etc.) come in through autolink plus `ld -t`.
   - The Clang modules (Vision, CoreML, Speech, AVFoundation) need no special flags.
   - Both are checked mechanically (step 2), not assumed.
4. **The device linker isn't the one the trace uses.** The device links with `otc_link` (lld); `dryrun.sh` uses Apple `ld`. The closure dry run proves the slice has the files. Only the simulator e2e (step 9), which runs the real `BuildService` path, proves lld resolves them.
5. **Location needs a framework the spec doesn't list.** It needs CoreLocation. MapKit will probably pull it in, but the probe source is traced too (step 2), so it's covered either way.
6. **The guest can only talk to the host through its log.** The guest's stdout goes to `<container>/Library/Logs/OnDeviceSwift/<runId>/output.log` (`ERK/Runtime/GuestCrashReport.swift:11`). There is no app group, so the probe sends its results as tagged stdout lines.
7. **Builds go through `ProjectStore` by project ID** (`BuildService.build(projectID:…)`, `host/Sources/BuildService.swift:82,122`). The probe is a real project created from bundled source. `bundle-resources.sh:11` already copies `samples/` into `.app/Samples/`, so the probe source lives at `samples/fwprobe.swift`: it is traced and bundled from one file.

## Overlap with project files
- **Not edited:** `GuestPackager`, `Project`, `ProjectStore`, `AgentTools`, `ProjectToolExecutor`, `AgentRunRecord`. The probe only calls `ProjectStore`'s existing create and write API.
- **`AgentPrompt.swift`:** one interpolated line in the **Target** section (`:8-13`). Project files adds a new section, so the edits shouldn't collide.
- **`RunsExporter.swift`:** gains the `fwprobe.json` and `fwprobe.jsonl` names in its file list. Small and additive.
- **"Run record":** read as a `Documents/runs/<stamp>-fwprobe/` folder, which is what `RunsExporter` shares. It is not `AgentRunRecord`. This keeps `agent.json`, which project files changes, untouched.

## Step 1: reproducible slice producer and sizes (TDD exception: build scripts)
- New `scripts/build-slice.sh`:
  - for each sample in `hello app macros` (later `frameworks fwprobe`) and each target in `ios sim`, run `dryrun.sh <t> <s>` into `work/trace/<t>-<s>`;
  - then run `make-sdk-slice.py` once per SDK into `work/dist/slice/<sdk>`;
  - then run `slice-sizes.py`;
  - finally run a **closure check**: `SLICE_ROOT=work/dist/slice dryrun.sh <t> <s>` for every sample, which must compile and link against the slice alone.
- `trace-all.sh` stays as it is. `build-slice.sh` replaces it as the documented producer.
- New `scripts/slice-sizes.py <slice> [--baseline notes/dryrun/slice-sizes.json]`:
  - groups bytes by owner: `System/Library/Frameworks/<X>.framework`, `usr/lib/swift/<X>` (overlay `.tbd`, `.swiftmodule` and `.swiftinterface` attributed to `X`), `usr/include/<x>`, and other;
  - writes JSON and a markdown table showing each group's delta from the baseline.
- Starting check: compare the rebuilt slice's file list with the current `work/dist/slice` (`diff <(cd A; find . | sort) <(cd B; …)`). It must match, or any drift is explained in `notes/dryrun/README.md`, before the frameworks change anything. Commit the baseline as `notes/dryrun/slice-sizes.json`.
- Verify: `heavy scripts/build-slice.sh` (background), then `python3 scripts/slice-sizes.py work/dist/slice/iphoneos`.

## Step 2: framework samples and the closure rules
- **`samples/frameworks.swift`:**
  - a `@main` SwiftUI app whose views and functions use the spec's minimal APIs: `AVPlayer(url:)`, an `AVAudioRecorder(url:settings:)` setup, `VideoPlayer`, `VNRecognizeTextRequest`, `MLModelConfiguration`, `Map`, `PhotosPicker`, `SFSpeechRecognizer`;
  - each framework sits in its own `#if !OMIT_<FW>` block, so marginal sizes can be measured;
  - `dryrun.sh` gains an optional `EXTRA_SWIFT_FLAGS` env for the `-D` flags.
- **`samples/fwprobe.swift`:** the probe guest (step 6). It is traced so the slice covers `AVCaptureSession`, `CLLocationManager`, `AVSpeechSynthesizer` and `SFSpeechAudioBufferRecognitionRequest`.
- **`make-sdk-slice.py`:** for every copied `X.framework/Modules/`, also copy `X.swiftcrossimport/**`, and the same for `usr/lib/swift/X.swiftcrossimport`.
  - Failing test first: `scripts/tests/test_make_sdk_slice.py` builds a fake SDK tree in which the trace names `AVKit.swiftinterface` but not the `.swiftoverlay`, and asserts the overlay is copied.
- **New `scripts/check-autolink.py <slice> <obj>…`:**
  - reads `LC_LINKER_OPTION` (`otool -l`);
  - asserts every `-lX` resolves to `usr/lib/swift/libX.tbd` or `usr/lib/libX.tbd`, and every `-framework X` resolves to `System/Library/Frameworks/X.framework/X.tbd`, including re-export targets;
  - lists anything unresolved.
- Starting check: `SLICE_ROOT=work/dist/slice scripts/dryrun.sh ios frameworks` fails today with `no such module 'AVFoundation'`, and `check-autolink.py` reports the new frameworks as unresolved.
- Verify:
  - `python3 -m pytest scripts/tests/test_make_sdk_slice.py`
  - `heavy scripts/build-slice.sh`: the closure check passes for all 5 samples × 2 targets
  - `scripts/check-autolink.py work/dist/slice/iphoneos work/trace/ios-frameworks/frameworks.o` (same for sim) exits 0

## Step 3: size budget
- `slice-sizes.py` reports the delta against the baseline for both slices.
- If the iphoneos delta is over 40 MB, `build-slice.sh --marginal` rebuilds the iphoneos slice 7 times, each with one `-D OMIT_<FW>` set. The marginal cost of a framework is the full slice minus the slice without it. Stop and report the table to Evan; dropping a framework is his call, per the spec.
- Also record the IPA and `.app` size deltas from the next device IPA build.
- Verify: tables saved in `notes/dryrun/README.md`.

## Step 4: usage descriptions on LiveProcess (config, no TDD)
- Add six keys to `host/project.yml` (LiveProcess `info.properties`, ~175-191) and mirror them in `host/LiveProcess/Info.plist`:
  - `NSCameraUsageDescription`
  - `NSMicrophoneUsageDescription`
  - `NSPhotoLibraryUsageDescription`
  - `NSPhotoLibraryAddUsageDescription`
  - `NSLocationWhenInUseUsageDescription`
  - `NSSpeechRecognitionUsageDescription`
- Each uses generic copy in the form "Apps you build in OnDeviceSwift can use the camera when they ask."
- Add a line under `vendor/LiveContainer/PATCHES.md:33` saying the usage strings were reintroduced.
- Check: `plutil -extract NSCameraUsageDescription raw <built>/PlugIns/LiveProcess.appex/Info.plist` fails before the change and passes after.
- Verify: `heavy scripts/build-host.sh` (sim), then the `plutil` check for all six keys.

## Step 5: probe record model (EditRunKit, pure)
- New `ERK/Diagnostics/FrameworkProbe.swift`:
  - `FrameworkProbeStep {name: camera|microphone|photos|location|speech, statusBefore, prompted: Bool?, authorization, works: Bool?, detail, elapsedMs}` (Codable, Sendable);
  - `FrameworkProbeRecord {schema: 1, startedAt, osVersion, deviceModel, buildSeconds, coldModuleCache: Bool, steps, finished: Bool}`;
  - `FrameworkProbeLog.prefix = "OSWPROBE "` and `parse(_ log: String) -> (steps, finished)`.
- Wire format: one JSON object per stdout line after the prefix, for example `OSWPROBE {"step":"camera","statusBefore":"notDetermined","prompted":true,"authorization":"authorized","works":true,"detail":"1920x1080 BGRA","elapsedMs":2140}`, ending with `OSWPROBE {"done":true}`.
- The parser ignores untagged lines, skips malformed or truncated lines (the capture log is capped and the guest can be killed mid-write), and keeps the last entry when a step repeats.
- Verdict per step:
  - `works`
  - `deniedAfterPrompt`
  - `deniedNoPrompt` (an extension point TCC never prompts)
  - `promptedNoCapture`
  - `notRun`
- Failing tests (`ERKT/Diagnostics/FrameworkProbeTests.swift`):
  - noise lines ignored
  - a truncated last line is dropped
  - no `done` line → `finished == false`
  - each verdict derives correctly
  - the record round-trips through JSON
- Verify: `cd host/EditRunKit && swift test --filter FrameworkProbeTests`

## Step 6: probe guest `samples/fwprobe.swift`
- A single-file SwiftUI app. "Start" runs the steps in order. Each step reads the authorization status before requesting, then requests it.
- `prompted` is true when `UIApplication.willResignActiveNotification` fires during the request; a system alert takes the scene's active state. If `statusBefore != notDetermined`, `prompted` is null.
- Capture per step:
  - **Camera:** an `AVCaptureSession` delivers one sample buffer (5 s timeout).
  - **Microphone:** `AVAudioRecorder` records 1 s and checks the file size is above 0.
  - **Photos:** a `PhotosPicker` result (user-driven; there is a "Skip" button). Picker access needs no authorization, so the library read/add status is recorded separately with `PHPhotoLibrary.requestAuthorization(for:)`.
  - **Location:** a `CLLocationManager.requestLocation` fix (10 s timeout).
  - **Speech:** `AVSpeechSynthesizer.write` renders the bundled phrase "the quick brown fox" into buffers fed to an `SFSpeechAudioBufferRecognitionRequest` (prefer on-device). `works` means the transcript contains "fox". There is no audio asset, so this doesn't depend on project files.
- Each result goes out with `print(prefix + json)` followed by `fflush`, and the app ends with the `done` line.
- Verify: it is part of step 2's closure check, and step 9 builds and launches it on the simulator.

## Step 7: Settings → Diagnostics → "Framework probe" (host)
- New `host/Sources/Diagnostics/FrameworkProbeRunner.swift` and `FrameworkProbeView.swift`, following `BackgroundSpike*.swift`.
- The runner:
  - finds or creates the "FrameworkProbe" project through `ProjectStore`'s existing API (its ID remembered in `UserDefaults`);
  - writes `Bundle.main/Samples/fwprobe.swift` as its only source on every run, so the bundled copy always wins;
  - calls `BuildService.build` and then `.run`, both injected as protocols;
  - creates `Documents/runs/<stamp>-fwprobe/`.
- On "Collect results", and automatically when the scene becomes active again, it reads the full `output.log` from `GuestCaptureLocation.directory(container:runId:)`, parses it with `FrameworkProbeLog`, and writes `fwprobe.jsonl` (the raw tagged lines) and `fwprobe.json` (the record).
- The view shows each step's verdict.
- Add the row next to "Background spike" in `host/Sources/UI/AgentSettingsView.swift:26`, and add `fwprobe.json` and `fwprobe.jsonl` to `RunsExporter`'s file list.
- Failing test: a unit test of the runner with a fake build/run and a fake log folder asserts the run folder contents and that a build failure records `buildFailed`. It goes in host tests if the app has a test target; otherwise extract the collect logic into `ERK/Diagnostics` and test it there.
- Verify: targeted test, then `heavy scripts/build-host.sh`.

## Step 8: agent prompt
- New `ERK/Agent/GuestFrameworks.swift`: `available = ["AVFoundation","AVKit","Vision","CoreML","MapKit","PhotosUI","Speech","CoreLocation"]` plus a `capabilityNote`.
- Two lines interpolated into the **Target** section of `AgentPrompt.system`:
  - the frameworks available to guest apps;
  - "Camera, microphone, photo library, location and speech recognition may be unavailable; check authorization and handle denial gracefully."
- Updating the note after the probe verdict is a later one-line follow-up, done once Evan has run the probe on the device.
- Failing tests (`AgentPromptTests`):
  - every name in `GuestFrameworks.available` appears in the prompt;
  - the denial note is present;
  - HealthKit, HomeKit and CloudKit are not listed.
- Verify: `cd host/EditRunKit && swift test --filter AgentPromptTests`

## Step 9: simulator e2e and link check
- New `scripts/sim-frameworks-e2e.sh`, modelled on `sim-agent-e2e.sh`. It uses a `ScriptedBackend` script, `FrameworksE2EScript`, next to the existing scripted scripts.
- For each of the 7 frameworks, the script writes a one-file app that uses the framework's API visibly at launch, then builds and runs it. The step passes when the build succeeds and `AgentAppRun` reports a launch with no crash after the settle time.
- Then it builds and launches `fwprobe.swift` without pressing Start.
- Record the cold build time (first AVFoundation import, with the module cache emptied) and the warm build time.
- The link test is `check-autolink.py` from step 2, run for both slices inside `build-slice.sh` so it fails the build.
- Verify:
  - `heavy scripts/build-slice.sh && heavy scripts/build-host.sh && heavy scripts/sim-frameworks-e2e.sh` (background)
  - integration gate: the full `cd host/EditRunKit && swift test` and the existing `heavy scripts/sim-agent-e2e.sh`

## Step 10: docs/history/RESULTS.md and notes
- A docs/history/RESULTS.md section covering:
  - the slice delta, total and per framework, for both SDKs;
  - IPA and `.app` deltas;
  - which frameworks link (dry-run closure, autolink check, simulator lld);
  - cold and warm build times;
  - a probe verdict table, marked "pending device" until Evan shares the runs zip.
- Update `notes/dryrun/README.md` with `build-slice.sh` as the producer.

## Risks
- **TCC from the `com.apple.ar.viewer` extension** may never prompt (`deniedNoPrompt`), or may attribute the request to the host app. That is what the probe is for; the outcome doesn't block merging.
- **Location in an extension:** CoreLocation may refuse when-in-use inside an extension process even when authorized. The probe records it.
- **Cold-compile cost:** the first build that imports AVFoundation or MapKit compiles large `.swiftinterface`s and `.pcm`s on the device, which could take far longer than today's 3–5 s warm edit→run. Step 9 measures it on the simulator; the device number comes from the probe's `buildSeconds`.
- **Version-gated Vision APIs:** guests target iOS 17, so the agent may reach for the iOS 18+ Swift Vision API (`RecognizeTextRequest`). That gives an availability error, which is a normal compile error the agent can fix.
- **Size:** AVFoundation, MediaToolbox and CoreMedia headers and `.tbd`s may push the slice past 40 MB. Step 3 handles that through Evan.

## Open questions (real decisions)
1. **Usage keys on the host app's Info.plist as well?** The spec says LiveProcess only. If TCC attributes to the containing app, the probe will show `deniedNoPrompt`, and a follow-up would mean another device round. Recommendation: stay with the spec and treat it as a follow-up if the probe shows that verdict.
2. **If the slice goes over budget,** which framework gets dropped is Evan's call per the spec. It's raised only if step 3 trips.

## Orchestrator resolutions (2026-12-04)
1. Q1: put the six usage descriptions in the host app's Info.plist as well as LiveProcess's. Evan tests everything in one device pass, so we cover both possible ways iOS could attribute the permission request instead of spending another device round. The probe still records which one actually prompts. The spec has been amended.
2. Q2: raised only if step 3 trips the 40 MB budget.
