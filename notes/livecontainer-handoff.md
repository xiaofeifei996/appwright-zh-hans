> **Superseded by Stage 6.** OnDeviceSwift now runs guests itself (embedded runtime, no hand-off to a separate
> LiveContainer install, no IPA, no localhost server). For installing and running today see `notes/device-steps.md`.
> This note is kept as the record of the Stage 3–5 hand-off.

# Spike 2b: device test — compiled apps in stock LiveContainer

Paste-ready for Evan. Device: iPhone 18 Pro, iOS 27.2.1.

## What to install

- **OnDeviceSwift** `OnDeviceSwift-run-sidestore.ipa`
  (61,803,697 B, sha256 `3b7da93d25ac443c00bb2907957a75ea1c2654c2dc9e2a482e3269c8caef21a8`).
  Sideload it with SideStore, the same way as spikes 1 and 2a. It replaces the
  earlier build. SideStore re-signs it.
- **LiveContainer 3.8.0** (latest release, 2026-07-17), or the current
  **nightly** if 3.8.0 crashes. Open issue #1735 reports a crash on iPhone 18
  Pro. Use the **standalone** build, installed **through SideStore** with the
  same Apple account as SideStore. Release IPAs:
  https://github.com/LiveContainer/LiveContainer/releases/download/3.8.0/LiveContainer.ipa.
  Nightly (2026-11-27):
  https://github.com/LiveContainer/LiveContainer/releases/download/nightly/LiveContainer.ipa.

## One-time LiveContainer setup (JIT-less mode is required on iOS 26+)

1. Install LiveContainer through SideStore. Keep its extensions and entitlements
   (`Keep App Extensions` / `Use Main Profile` if SideStore asks).
2. In LiveContainer, go to **Settings → JIT-Less → Import Certificate From
   SideStore**.
3. Go to **Settings → JIT-Less Mode Diagnose**. Every row should be green:
   - App Group ID, App Group Accessible and Store
   - Certificate Data Found and Certificate Password Found
   - Certificate Team ID matches Expected Team ID
   - Certificate Status = Valid
4. Tap **Test JIT-Less Mode**. It should say "JIT-Less Mode Test Passed".
   If anything is red, follow
   https://livecontainer.github.io/docs/faq/jit-less-mode-setup and stop there:
   our guests can't run until this passes.

## Step 0: is LC itself OK on this phone? (kill-criterion check)

Install a known-good, unencrypted IPA into LC (its **+** button, then pick the
file) and launch it. App Store downloads are FairPlay-encrypted and LC can't run
them, so use an open-source app's release IPA or an Xcode export of one of your
own apps.
- **If LC crashes or can't run it:** stop and report. That's an LC/iOS problem
  (likely #1735), not our output.
- **If it works:** note the LC version and whether you used the release or the nightly.

## Test A: SwiftUI app sample, fixed bundle ID

1. Open OnDeviceSwift. Set **Sample = app**, **Module cache = warm** (cold is
   fine the first time) and **Per-build bundle ID = off**. Tap **Compile + link**.
   The **LiveContainer** section appears with Bundle ID
   `studio.blackpaw.guest.app` and IPA ≈ 100 KB.
2. Tap **Run in LiveContainer**. LiveContainer should open by itself and
   install "App #N" with a progress bar. (Our app serves the IPA from
   127.0.0.1 once: the server stops after the first full download, or about
   25–30 s after our app goes to the background. LC fetches it at once. If
   the install fails, tap Run again.)
   - First install: no prompt.
   - Later runs: LC asks "There is an existing application with the same bundle
     identifier. Replace one or install as new." **Choose Replace.** "Install
     as new" creates `<id>_<time>.app`, and our Launch button would then open
     the old copy.
3. LC does **not** launch the guest after installing (checked in LC's source).
   Launch it in one of two ways:
   - switch back to OnDeviceSwift and tap **Launch in LiveContainer**, or
   - tap "App #N" in LC's list.
4. Expected result: a white screen with "Hello" and a "Tapped 0" button that
   counts taps.
5. Run it again for a second iteration. Force-quit OnDeviceSwift (it allows one
   compile per process), reopen, then Compile + link → Run in LiveContainer →
   Replace → Launch. **Count the taps and prompts.**

## Test B: macros sample, per-build bundle ID

Same as Test A, with **Sample = macros** and **Per-build bundle ID = on**. The
bundle ID is `studio.blackpaw.guest.macros.b<N>` and the IPA is ≈ 270 KB.
- Expect no replace prompt. A new "Macros #N" appears in LC on every build.
- Expected screen:
  - "Macros on device"
  - "@Observable count: 0"
  - "@Entry: from @Entry"
  - "#Predicate starred: 2"
  - "@TaskLocal: req-42"
  - "@DebugDescription: macros.Point(x: 3, y: 4)"
  - a blue circle and a **Tap** button that animates it.
- Run a second iteration as in Test A. Compare the friction with Test A.

## If "Run in LiveContainer" doesn't reach LC

Tap **Open in… (share sheet)** and pick LiveContainer. Note whether LC installs
the app directly or asks which guest app should open the file. If it asks,
this path doesn't install. Report what you saw.

## Report back

- **Data:** OnDeviceSwift → Results → **Share all runs (.zip)**. Each run's
  `log.txt` has timestamped `handoff:` lines. `result.json` has
  `guest.{bundleId, ipaBytes}` and `handoff.{method, serverRequestCount,
  ipaServedCount, installOpenResult, launchOpenResult, shareActivity}`.
  `serverRequestCount ≥ 1` means LC fetched the IPA.
- **By eye:**
  1. Did LC open, install and run each guest?
  2. The exact prompts and alerts, with their text.
  3. Taps per iteration, from Compile + link to the guest UI.
  4. Seconds from tapping Run to the guest UI.
  5. Which bundle-ID mode was less friction.
- **If a guest crashes:** LC usually shows the error on its next launch. Send a
  screenshot of it, plus Settings → Privacy & Security → Analytics Data entries
  named `LiveContainer*` or `App*`/`Macros*`.
