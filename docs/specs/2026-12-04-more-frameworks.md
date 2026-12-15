# More Apple frameworks for guest apps

Owner: Evan. Created 2026-12-04. Builds on the SDK slice (`scripts/make-sdk-slice.py`) and the embedded runtime.

## Goal
Agent-built apps can use AVFoundation, AVKit, Vision, CoreML, MapKit, PhotosUI and Speech. Where iOS allows it, they can also use the camera, microphone, photo library, location and speech recognition.

## Decisions (Evan, 2026-12-04)
- **Frameworks are built in parallel with project files** (`docs/specs/2026-12-04-project-files.md`).
- **No shell tool.** iOS forbids spawning processes; targeted tools are used instead.

## Today
- **SDK coverage:** the SDK slice holds only what the three traced samples touched: 36 frameworks, 53 MB. None of the frameworks above is present.
- **Linking:** it uses Swift autolink entries with no `-framework` flags, so a framework works once its `.swiftinterface`, `.tbd`, headers and module maps are in the slice.
- **Permissions:** guests run in the LiveProcess extension. iOS reads privacy prompts from that extension's Info.plist, which has no usage descriptions. It is unknown whether iOS grants camera or microphone to this extension point at all.

## Design
1. **Trace the new frameworks into the slice.**
   - A new sample, `samples/frameworks.swift`, imports and uses each framework minimally:
     - an `AVPlayer` and an `AVAudioRecorder` setup;
     - an AVKit `VideoPlayer`;
     - a `VNRecognizeTextRequest`;
     - a CoreML `MLModel` configuration;
     - a MapKit `Map`;
     - a PhotosUI `PhotosPicker`;
     - an `SFSpeechRecognizer`.
   - It is traced through the existing dry run, so `make-sdk-slice.py` closes over its files as it does for the other samples.
   - **Size budget:** the slice grows by at most 40 MB. If it grows more, report per-framework sizes and drop the largest, with Evan's call.
2. **Permissions in the LiveProcess and host app Info.plists.** Both get the keys, because iOS may attribute the request to either; the probe records which.
   - Add usage descriptions for the camera, microphone, photo library (read and add), location when in use, and speech recognition. Each is generic, for example: "Apps you build in OnDeviceSwift can use the camera when they ask."
   - These are build-time keys and apply to every guest. A guest's own plist can't add keys.
3. **Device probe** (Settings → Diagnostics → "Framework probe", which builds and runs a guest).
   - **Probe guest:** it requests each permission in turn and records whether the prompt appeared, the authorization result and whether the capture actually works:
     - one camera frame;
     - one second of audio;
     - one photo-picker result;
     - one location fix;
     - one speech-recognition result from a bundled phrase.
   - **Results:** written to the run record, which is shared with the runs.
4. **Agent prompt.**
   - One line lists the frameworks available to guest apps.
   - One line marks camera, microphone and the rest as "may be unavailable; handle denial gracefully".
   - After the probe verdict, the line is updated to what actually works.
5. **HealthKit, and frameworks that need entitlements** (HomeKit, CloudKit, push notifications) are out. If the agent imports one, it gets the normal compile or link error.

## Out of scope
- Entitlement-gated frameworks.
- Per-guest Info.plist keys.
- Adding frameworks beyond the list on demand. That comes later, through the same trace step.

## Licensing
This bundles more Apple SDK stub files, which widens the existing open question about redistributing SDK files. It's tracked as a follow-up. Nothing here goes public.

## Verification
- **Build:** the slice rebuilds, and the new size and per-framework sizes are reported.
- **Simulator:**
  - A scripted agent e2e builds `samples/frameworks.swift`-style code for each framework: it compiles, links and launches on the stub runtime.
  - A link test confirms that every new framework resolves its autolink entries.
- **Unit tests:** the prompt lists the frameworks.
- **Device (Evan):**
  - Run the framework probe and share the run.
  - Ask the agent for "a QR code scanner" or "a voice memo app", and judge it.
- **Done:** a docs/history/RESULTS.md section covering the slice size delta, which frameworks link, and the probe verdict per permission.
