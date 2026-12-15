# Export a built app as an IPA and open it in SideStore

Owner: Evan. Created 2026-12-06. Evan asked: "have appwright have an option to generate an ipa for an app and open it in sidestore."

## Goal
Any app you've built in Appwright can become a real, standalone app on your phone. Appwright packages it as an `.ipa` and hands it to SideStore, which signs it with your certificate and installs it. The installed app then runs on its own, without Appwright or LiveContainer.

## Today (from the explore pass)
- The guest is linked as a normal `MH_EXECUTE` with `LC_MAIN` (`BuildArgs.link`). It is ad-hoc signed and depends only on `-lSystem` and `/usr/lib/swift`. LiveContainer patches it to a dylib only at load time, so the file on disk is already a standalone-style executable.
- `GuestPackager.infoPlist` sets the bundle ID, executable, MinimumOSVersion, UIDeviceFamily and UILaunchScreen. It has **no icon** and **no usage strings**: those come from the host's plist while the app runs in LiveContainer.
- Capture, screenshots and the run window live in the LiveContainer runtime (P-09 and P-10), not in the guest.
- SideStore declares `com.apple.itunes.ipa` as a document type, and `AppDelegate.open` imports a `.ipa` file URL. That means "Open in SideStore" from the share sheet is the delivery route.
- The repo has no zip writer.

## Design
1. **Entry point.** The project ⋯ menu and the Apps tile context menu get **Export to SideStore…**. It is disabled when there's no successful build, using the same rule as the run link's "Build this app first". It is also disabled while the agent is running on this project.
2. **Packaging.** Start from the last successful build's `.app`, the same bundle `launchInstalled` uses, so nothing is recompiled. Copy it into a staging folder `Payload/<App Name>.app` and patch the copy's Info.plist:
   - `CFBundleIcons` plus a 120 px and 180 px PNG rendered from `AppIconView`, reusing the s20 home screen renderer;
   - `CFBundleDisplayName` set to the project name;
   - `CFBundleShortVersionString` `1.0` and `CFBundleVersion` set to the project's build counter, so each export is newer than the one before;
   - every usage-description string the slice's frameworks can trigger, the same strings the host carries, because a standalone app with no string crashes on access;
   - the bundle ID stays the project's existing guest bundle ID, so re-exporting updates the installed app in place, and SideStore appends the team ID as it does for everything.
   - The original build is never modified.
3. **Zip.** A small stored (uncompressed) zip writer in EditRunKit, with no dependency. It writes `Payload/…` entries, rejects symlinks while walking, and writes the file to `Caches/Exports/<App Name>.ipa`. Old exports are deleted on the next export and when the project is deleted.
4. **Hand-off.** A share sheet (`UIActivityViewController`) with the `.ipa`. SideStore shows up as "Open in SideStore", and Save to Files works too. Above the share sheet, a short sheet explains the steps:
   - "SideStore will sign and install it. The installed app keeps its own data, separate from Appwright, and doesn't get agent screenshots or crash capture."
   - "It counts toward your SideStore app limits."
   - It has an **Export** button and a progress state while it zips. Expect about 1 second, but make no promise.
5. **Errors.** If the build is missing, show "Build this app first." If staging, the zip or the disk fails, show a one-line error and remove the staging folder.

## Out of scope
- Signing in Appwright.
- Auto-installing without the share sheet.
- A `sidestore://install?url=` route (unconfirmed, and it needs an http server).
- Exporting a debug-to-release rebuild, or optimization flags.
- Custom icon art.
- Exporting the project's source.
- Keeping exported apps in sync with Appwright.

## Verification
- **Unit tests:**
  - the zip writer's output can be read back by `unzip` in a test, or by the Apple Archive or Compression reader, and keeps the `Payload/<Name>.app/...` layout;
  - symlinks are rejected;
  - the patched plist has icons, display name, version and the usage strings, and the original build stays untouched;
  - the build counter makes each version higher than the last;
  - stale exports are cleaned up;
  - the menu item is disabled with no build.
- **Simulator:** `-ui-demo` scenes for the export sheet in light, dark and AX5. An e2e exports a demo app, and the script unzips it and checks the Mach-O type, the plist and the icon files with `plutil` and `otool -h`.
- **Device (Evan), where the real unknowns are:**
  - Does SideStore appear in the share sheet?
  - Does it accept the ad-hoc-signed binary and install it?
  - Does the installed app launch standalone?
  - Does a re-export update it in place?
  - Does a Contacts or Calendar app show its permission prompt?
