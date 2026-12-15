# Spike 2b: run the compiled app via stock LiveContainer

Owner: Evan. Created 2026-12-02. Status: feasibility spike, POC only. Builds on
spike 1 and spike 2a (`RESULTS.md`).

## Question
Can an app our on-device compiler produced be handed to a stock, unmodified
**LiveContainer** (LC) on the same iPhone, and then installed and run there?
The goal is the fewest manual taps per edit→run iteration.

## Decisions (Evan, 2026-12-02)
- Use stock LiveContainer. Don't write our own loader or fork LC.
- Skip the prebuilt module cache.

## Known facts (research, `notes/livecontainer-research.md`)
- LC loads a guest by patching MH_EXECUTE to MH_DYLIB, then `dlopen`ing it and
  calling its `LC_MAIN` entry, in-process after a relaunch. iOS 26+ needs
  JIT-less mode. In that mode LC signs the guest itself with ZSign and the
  certificate imported from SideStore.
- `livecontainer://install?url=<url>` installs an IPA. A `file://` URL must
  point somewhere LC can read, and our container isn't readable to it. LC
  allows http to localhost.
- `livecontainer://livecontainer-launch?bundle-name=<id>` launches an
  installed guest.
- Reinstalling with the same bundle ID shows a replace/install-new prompt.
- Open issue #1735: a crash on iPhone 18 Pro. The latest release is 3.8.0,
  with nightlies after it.

## Plan
1. **Package:** after linking, wrap the output in an `.app` and zip it as an
   `.ipa` in Documents.
   - The `.app` gets a minimal Info.plist (bundle ID, executable,
     `UILaunchScreen`, supported platforms, `MinimumOSVersion`).
   - Link with `-headerpad_max_install_names` so LC has room to add load
     commands.
   - Keep `LC_MAIN`.
   - Packaging must be in-process: no `zip` binary. Use the
     `NSFileCoordinator` `.forUploading` trick or a minimal zip writer.
2. **Sanity check on the simulator:** install the packaged `.app` with
   `simctl install` (ad-hoc signed sim-target build) and confirm it runs. This
   proves the packaging. The simulator doesn't validate LC itself.
3. **Hand off:** add a "Run in LiveContainer" button.
   - Serve the IPA from an in-app HTTP server on 127.0.0.1 (Network.framework
     `NWListener`), wrapped in a background task so it survives our app being
     backgrounded.
   - Open `livecontainer://install?url=http://127.0.0.1:<port>/<name>.ipa`.
   - Fallback: a share-sheet button ("Open in LiveContainer").
   - Log every handoff event to the run log.
4. **Iteration friction:** add a toggle between a fixed bundle ID (expect the
   replace prompt each time) and a per-build suffix (`.b<N>`, which avoids the
   prompt but piles up guest apps). The device run decides which one is less
   friction.
   - If installing launches the guest by itself, good. If not, add a second
     button that calls `livecontainer-launch?bundle-name=`.
5. **Device:** build the IPA (same packaging and signing as the earlier
   spikes) and hand it to Evan through the orchestrator. Include prerequisites:
   LiveContainer installed (3.8.0 or nightly) in JIT-less mode with the
   SideStore certificate imported. Stop and wait for his report and results.

## Measure
- **Reaching LC:** whether LC receives the IPA and how.
- **Prompts:** how many prompts or taps each iteration needs.
- **Running:** whether the guest runs. Run the hello app (SwiftUI) and the
  `macros` app.
- **Timing:** time from tapping Run to the guest UI appearing. Evan judges this
  by eye.
- **Size:** IPA size per guest.

## Kill criteria
Stop and report, without heroics, if:
- LC 3.8.0 or nightly can't run any guest on Evan's iPhone 18 Pro on iOS
  27.2.1. Check this first with an App Store-built app, so an LC bug isn't
  blamed on our output.
- LC runs other apps but our compiled guests crash, and the cause is outside
  our packaging or link flags.
- No handoff works without the user moving files by hand.

## Out of scope
Our own loader, an LC fork, the module cache, and the agent loop.

## Deliverable
Append a "Spike 2b" section to `RESULTS.md`: go/no-go, the handoff method,
taps per iteration, which bundle-ID mode won, blockers, and a recommendation.
Commit as you go.
