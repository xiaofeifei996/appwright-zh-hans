# Device steps: install, sign and run on an iPhone

For Evan. Stage 6 Phase 1: OnDeviceSwift runs the apps it builds inside itself. There is no separate
runtime app to install and nothing to enable for it. Device: iOS 27.2.1, installed with SideStore.

## 1. Install OnDeviceSwift with SideStore

1. Build the IPA on the Mac: `scripts/build-device-ipa.sh <tag>` (for example `s6p1`). It writes
   `work/dist/<AppName>-<tag>.ipa`; the script prints the sha256.
2. Get the IPA onto the iPhone and open it in SideStore (My Apps → +).
3. SideStore re-signs it with your Apple ID and installs it. If an older OnDeviceSwift is installed,
   SideStore replaces it. A standalone copy of the old runtime app, if you still have one, is not used
   and can stay or go.

### App IDs

SideStore registers two App IDs, each with the team ID appended:

| Part | Bundle ID in the project | After SideStore |
|---|---|---|
| Host app | `studio.blackpaw.ondeviceswift` | `studio.blackpaw.ondeviceswift.<TEAMID>` |
| LiveProcess extension | `studio.blackpaw.ondeviceswift.LiveProcess` | `studio.blackpaw.ondeviceswift.<TEAMID>.LiveProcess` |

Phase 0 used `52M9C6892K` as the team ID (see `docs/history/RESULTS.md`, "App IDs"). Keep the bundle IDs fixed: a free
Apple ID allows 10 App IDs per 7 days, so renaming them between installs can use up the quota. Phase 1
adds no new App IDs. The app finds the extension at runtime, so the rewritten ID needs no code change.
Settings → Runtime shows "Installed" when the extension is present.

## 2. Import the signing certificate

Guests are signed with the certificate SideStore uses for OnDeviceSwift.

1. In OnDeviceSwift open Settings (More menu) → Signing certificate → **Import from SideStore**.
2. SideStore opens and hands the certificate back to OnDeviceSwift. The app stays responsive while it
   checks the certificate.
3. Settings shows the team ID. "Not imported" means it did not arrive; tap Import again.

The certificate and its password live in the Keychain of this device. They are never written to run
records or shares. After SideStore refreshes the certificate, import again if Build & Run reports
"The signing certificate was rejected".

## 3. Build & Run

1. Open a project and tap **Build & Run**. The compiled app opens full screen over the editor.
2. The floating capsule at the top has **Back to editor** (the app keeps running), **Stop** and **Rebuild**.
3. With the app running, the project toolbar shows **Show app** (bring it back) and **Stop app**.
4. Edit and Build & Run again: the old app is stopped and the new one starts. Its data stays between builds.
5. If the app crashes, the editor shows "App stopped (crashed)" with how long it ran. The editor keeps
   running; a crash only ends the guest.

## 4. The agent

Ask the agent for a change. It builds as many times as it needs; after the run ends, the request's
final build opens over the chat. A build never launches in the middle of a request.

## 5. Share the runs

More menu → Share All Runs. Each run's `result.json` has a `launch` record (install, sign, launch time
and outcome). It holds no certificate or password.
