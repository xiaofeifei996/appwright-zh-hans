# Entitlements and usage strings

What Appwright asks iOS for, and why. Source of truth: `host/project.yml` and the `.entitlements` files next to it.

## Entitlements

| Target | Entitlement | Why |
| --- | --- | --- |
| Appwright (app) | `com.apple.developer.kernel.increased-memory-limit` | The Swift compiler and linker run inside the app process. A normal iOS app is killed at a much lower memory ceiling than a build needs. |
| LiveProcess (extension) | `com.apple.developer.kernel.increased-memory-limit` | The built app runs in this extension. It gets the same raised limit so the guest has room to work. |
| LiveProcess (extension) | `get-task-allow` | See below. |
| Appwright Activity (Live Activity widget) | none | The entitlements file is empty. |

### Why LiveProcess carries `get-task-allow`

Appwright does not need it. JIT is not required.

The apps you build run in LiveProcess in JIT-less mode: Appwright signs each one with the certificate you import, and iOS accepts that signature without a debugger attached. Nothing in Appwright's code attaches a debugger, enables JIT or reads the entitlement.

The entitlement is inherited from LiveContainer, whose LiveProcess extension carries it, and the vendored runtime keeps a check for it:

- LiveContainer's loader (`vendor/LiveContainer/LiveContainer/LCBootstrap.m`, `checkJITEnabled`) reads the process's `CS_DEBUGGED` flag. If a debugger happens to be attached, it relaxes dyld's library validation. With a certificate imported, which is how Appwright runs, it never waits for or demands JIT.
- The other use is in code Appwright doesn't ship a way to reach: running 32-bit guests, which needs JIT.

So it only matters when someone attaches a debugger to LiveProcess by hand, for example Xcode or a JIT enabler on the device. Without the entitlement that attach would be refused.

It sits on LiveProcess only; the main app does not have it. What it means for users: another process with the right privileges can attach to LiveProcess, as with any sideloaded debug build. LiveProcess only runs apps you built in Appwright. The sideloading tools (SideStore, AltStore Classic) keep the entitlement when they re-sign, and it shows up in the source's `appPermissions` list, which AltStore checks against the binary.

It is a candidate for removal. Dropping it would also mean changing `host/project.yml`, `host/LiveProcess/LiveProcess.entitlements` and `EntitlementsGuardTests`, and re-running a guest build on a device, which has not been done.

## Usage strings

Apps you build run inside Appwright and its LiveProcess extension, so iOS shows its privacy prompts using these strings from the host's `Info.plist`. A guest's own plist cannot add keys. Each one is shown only when a guest app actually asks for that permission.

| Key | Text | App | LiveProcess |
| --- | --- | --- | --- |
| `NSCameraUsageDescription` | Apps you build in Appwright can use the camera when they ask. | yes | yes |
| `NSMicrophoneUsageDescription` | Apps you build in Appwright can use the microphone when they ask. | yes | yes |
| `NSPhotoLibraryUsageDescription` | Apps you build in Appwright can use your photo library when they ask. | yes | yes |
| `NSPhotoLibraryAddUsageDescription` | Apps you build in Appwright can add to your photo library when they ask. | yes | yes |
| `NSLocationWhenInUseUsageDescription` | Apps you build in Appwright can use your location while they are open, when they ask. | yes | yes |
| `NSSpeechRecognitionUsageDescription` | Apps you build in Appwright can use speech recognition when they ask. | yes | yes |
| `NSBluetoothAlwaysUsageDescription` | Apps you build in Appwright can use Bluetooth to talk to nearby devices when they ask. | yes | yes |
| `NSContactsUsageDescription` | Apps you build in Appwright can read your contacts when they ask. | yes | yes |
| `NSCalendarsFullAccessUsageDescription` | Apps you build in Appwright can read and change your calendar events when they ask. | yes | yes |
| `NSCalendarsWriteOnlyAccessUsageDescription` | Apps you build in Appwright can add events to your calendar when they ask. | yes | yes |
| `NSRemindersFullAccessUsageDescription` | Apps you build in Appwright can read and change your reminders when they ask. | yes | yes |
| `NSFaceIDUsageDescription` | Apps you build in Appwright can use Face ID to confirm it is you when they ask. | yes | yes |
| `NSMotionUsageDescription` | Apps you build in Appwright can use your device's motion data when they ask. | yes | yes |
| `NSLocalNetworkUsageDescription` | App: "Connect to model servers on your network. Apps you build in Appwright can also connect to devices on your local network when you allow it." LiveProcess: "Apps you build in Appwright can connect to devices on your local network when you allow it." | yes | yes |

Both plists carry the same 14 keys; only the local-network text differs.

## Other `Info.plist` capabilities

These are not entitlements, but they widen what the app may do:

- `UIBackgroundModes: processing` and `BGTaskSchedulerPermittedIdentifiers` (`<bundle id>.agent.*`, with and without the team ID that SideStore appends): lets the coding agent finish a request when the app is in the background.
- `NSSupportsLiveActivities`: the agent's progress Live Activity.
- `NSAppTransportSecurity` / `NSAllowsLocalNetworking`: plain `http` only to local addresses, for a custom model endpoint on the LAN.
- `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`: projects and exports show up in the Files app.
- URL scheme `appwright`: run links, agent deep links and the certificate callback from SideStore/AltStore.
