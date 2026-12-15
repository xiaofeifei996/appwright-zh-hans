# Stage 6: run full guest apps ourselves (embedded LiveContainer runtime)

Owner: Evan. Created 2026-12-04. Builds on Stages 3–5 (`docs/history/RESULTS.md`).

## Goal
Build & Run and the agent's handoff launch the compiled app inside OnDeviceSwift itself. A separate
LiveContainer install, the IPA, the localhost server, the `livecontainer://` URLs and LC's multitask
setting are no longer needed. Guests are full `@main` SwiftUI apps, as they are today.

## Decisions (Evan, 2026-12-04)
- **Full apps, the way LC runs them.** This is not a view-only preview.
- **Embed LC's runtime from a pinned commit; AGPL-3.0 accepted.** The app's source will be
  distributed under AGPL-3.0.

## Design
1. **Vendored runtime.** The pin is LiveContainer `f7965ef` (nightly 2026-11-27, known good on
   iOS 27.2.1).
   - **Location.** It is vendored under `vendor/LiveContainer/`. Upstream files stay unchanged,
     except for a small patch set in `vendor/LiveContainer/PATCHES.md`.
   - **Components.**
     - LiveContainerShared, built as a framework from LCBootstrap, LCMachOUtils, LCSharedUtils,
       Tweaks, LivePlugInSupport and litehook.
     - The LiveProcess app extension.
     - ZSign, with OpenSSL.xcframework.
     - LCAppInfo and LCContainer.
     - The host-side scene hosting: AppSceneViewController and UIKitHooks.
   - **Dropped.** LC's UI, SideStoreSupport, the share, launch and widget extensions, and
     TweakLoader (set through `dontInjectTweakLoader` and `dontLoadTweakLoader`).
   - **Build.** It is built by our XcodeGen project, and `scripts/build-device-ipa.sh` stays the
     entry point.
2. **Guest process.** Every guest runs in our LiveProcess extension, which is LC's multitask
   model. A guest crash or `exit` ends only the guest; the editor survives.
   - One guest runs at a time. Build & Run on a running project terminates the old guest first.
3. **Install, replacing the IPA and HTTP handoff.**
   - After lld, write `Documents/Applications/<bundleId>.app` and the guest's `LCAppInfo.plist`.
     Each project keeps its guest data container across rebuilds (`Data/Application/<uuid>`).
   - Then run LC's patch and sign (`patchExecAndSignIfNeed`), which includes the copy, delete,
     move inode trick, and verify the signature with `checkCodeSignature` before launch.
4. **Signing certificate.**
   - **Import.** Settings → "Import certificate from SideStore" opens
     `sidestore://certificate?callback_template=ondeviceswift://certificate?...`.
   - **Storage.** The p12 and its password are stored in the Keychain
     (WhenUnlockedThisDeviceOnly). They are never logged and never put in run records or shares.
   - **Missing or rejected cert.** If the cert is missing, or `checkCodeSignature` rejects it,
     Build & Run explains why and offers to import.
   - **App group.** No app group: the cert reaches LiveProcess through the extension request,
     not through shared defaults. If that fails on the device, the fallback is an app group
     registered via `ALTAppGroups`.
5. **UI.**
   - **Guest view.** The guest is presented full screen over the editor: the hosted scene view,
     with a small floating control that offers Back to editor (the guest keeps running), Stop and
     Rebuild.
   - **Re-entry.** While a guest is running, the project toolbar shows "Show app".
   - **Crash.** If the guest crashes, the editor shows "App stopped (crashed)" plus whatever exit
     info we get.
   - **Same everywhere.** The agent's success handoff and Build & Run take the same path.
6. **Removed.**
   - Code: `Handoff.swift`, `IPAServer.swift`, `AutoLaunchController.swift`.
   - Config: the LC URL queries in `project.yml`.
   - Docs: the LC prerequisites in the docs and on the device test steps.
   - The run records' handoff fields become launch fields: install, sign, launch time, and the
     guest outcome.
7. **Licensing.** Add `LICENSE` (AGPL-3.0) and `NOTICE`, crediting LiveContainer (AGPL-3.0), zsign
   (MIT), OpenSSL (Apache-2.0) and litehook, plus an Acknowledgements screen in Settings.

## Phasing
- **Phase 0: device spike (gate).** This is a host build with the vendored runtime, a hard-coded
  Stage 3 Hello.app, the cert import, patch/sign, and a launch in a modal.
  - Pass criteria:
    - SideStore installs the extension.
    - The guest renders and takes touch and keyboard input.
    - A guest `SIGKILL` leaves the editor running.
    - 3 rebuild and relaunch cycles work.
    - Record the App IDs used.
  - Kill: the extension is not found, scene hosting fails, or the signature is refused. In any of
    those cases, stop and report; stock LC stays.
- **Phase 1: integration.** Install and launch are wired into Build & Run and the agent handoff,
  with the UI from §5 and the removals from §6. This starts only after Phase 0 passes.

## Out of scope
- Running more than one guest at once, a dock, or windowed multitasking.
- TweakLoader, guest tweaks, and keychain isolation for guests.
- Importing a cert from anywhere other than SideStore (.p12 file import is a follow-up).
- Running pre-existing third-party IPAs.

## Verification
- **Unit (EditRunKit and host logic):**
  - the installer's bundle and plist layout
  - the cert callback parsing, including the rejection of malformed input
  - that the cert is kept out of run records
- **Simulator:** the Stage 3, 4 and 5 e2e scripts pass with the launch step stubbed. The scene
  hosting is device-only.
- **Device (Evan):**
  - Phase 0 is the spike checklist.
  - Phase 1:
    1. Uninstall standalone LC, or ignore it.
    2. Import the cert.
    3. Build & Run three times.
    4. Ask the agent for one follow-up.
    5. Crash a guest deliberately.
    6. Share all runs.
- **Done:** a docs/history/RESULTS.md "Stage 6" section covering the Phase 0 verdict, edit→run time against
  Stage 3's 11–18 s, App IDs used, crash isolation, and the device verdict.
