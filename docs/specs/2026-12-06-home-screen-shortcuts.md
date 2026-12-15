# Home screen icons for built apps, through Shortcuts

Owner: Evan. Created 2026-12-06. Evan asked for a way to add apps he creates to the home screen, "like LiveContainer", and chose the Shortcuts route (B) over a web clip profile.

## Goal
An app the agent built can sit on the iPhone home screen with its own name and icon. Tapping it opens straight into that app, through Appwright, without a rebuild.

## Today
- The `appwright` URL scheme exists. The router handles `appwright://agent/<projectUUID>` (`AgentDeepLink`, `AgentDeepLinkRouter`, the `App.swift` `.onOpenURL`).
- `GuestLauncher.launchInstalled(bundleId:projectID:)` launches an already-installed build without rebuilding. The Apps home tiles use it.
- A project's icon is an SF Symbol plus a tint (`AppIcon`), drawn by `AppIconView`, which is a pure SwiftUI view.

## Design
1. **Run link.** `appwright://run/<projectUUID>` opens the project's last build with `launchInstalled`.
   - **No installed build:** open the project instead and show "Build this app first", using the existing banner or toast style.
   - **Unknown project:** open the Apps home screen and show "That app no longer exists."
   - **Cold launch:** if the link arrives while the app is starting up, launch once the runtime is ready, not before.
   - **Agent running on another project:** launching is allowed, same as tapping the tile today.
2. **App Intent "Open App".**
   - `OpenBuiltAppIntent`, with `openAppWhenRun = true`, takes an `AppProjectEntity`.
   - The entity shows the project's name, with the symbol as its image where the API allows.
   - Its query lists projects (suggested entities are the most recent first) and supports string search by name.
   - `perform` sends the run link through the same router as item 1.
   - An `AppShortcutsProvider` offers the phrase "Open \(project) in Appwright", so apps show up in Spotlight and Siri.
   - Deleting a project makes its entity unresolvable. The intent then fails with "That app no longer exists."
3. **Add to Home Screen sheet.** It is reached from the project ⋯ menu and from the Apps home tile's context menu. It shows:
   - The icon preview: `AppIconView` rendered with `ImageRenderer` as a 1024×1024 PNG, opaque, without rounded corners (iOS applies its own mask). Below it, the app name.
   - **Step 1, Save Icon:** a share sheet with the PNG named `<App Name>.png`. Save Image and Save to Files work there, and it needs no photo-library permission.
   - **Step 2, Open Shortcuts:** opens the Shortcuts app. The guide text reads: tap +, add the "Open App" action from Appwright, choose <App Name>, then Share → Add to Home Screen, tap the icon and choose the saved image, then name it <App Name>.
   - **Copy Link:** the `appwright://run/<id>` URL, for users who prefer Shortcuts' "Open URLs" action. It is a small secondary button.
   - The steps are numbered, the text follows the HIG, and the sheet works in light, dark and AX5.
4. **No new permissions,** and nothing changes for SideStore. Info.plist needs no keys beyond what App Intents needs.

## Out of scope
- Web clip profiles.
- Creating the shortcut automatically (iOS doesn't allow it).
- Custom icon artwork beyond the symbol plus tint.
- Launching without Appwright opening first.

## Verification
- **Unit tests:**
  - run-link parsing, including bad and missing UUIDs;
  - routing outcomes: installed means launch, no build means open with a notice, unknown means the home screen with a notice;
  - the cold-start queueing launches once the runtime is ready;
  - the entity query lists and searches projects, and a deleted project fails to resolve;
  - the intent's perform hands the right link to the router.
- **Simulator:**
  - `-ui-demo` scenes for the sheet in light, dark and AX5;
  - `xcrun simctl openurl <udid> appwright://run/<id>` launches an installed demo app, a build-less one shows the notice, and an unknown one shows the home screen;
  - the rendered PNG is 1024×1024 and opaque.
- **Device (Evan):** follow the sheet's guide for one app, tap the home screen icon, and confirm it opens straight into the app. Also check that "Open <app> in Appwright" works from Spotlight.
