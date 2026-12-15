# Apps home screen

Owner: Evan. Created 2026-12-04. Builds on Stage 6 (embedded runtime, `docs/specs/2026-12-04-embedded-runtime.md`).

## Goal
A home screen of installed apps: tap an icon to launch that app straight away, without opening its project
or rebuilding.

## Decisions (Evan, 2026-12-04)
- **Two tabs: Apps and Projects.** Apps is a launch-only grid. Projects is today's list, used for editing.
- **A symbol and colour per app.** Each project stores an SF Symbol and a tint. The agent picks them, and
  the user can edit them.

## Design
1. **Tabs.** The root becomes a `TabView` with two tabs: **Apps** (the default) and **Projects**.
   - **Projects** is the current `NavigationStack` with `ProjectListView`, unchanged.
   - The guest cover stays attached at the root, so a launch from either tab presents the same way.
2. **Apps grid.** It shows one tile per project whose guest is installed (`Documents/Applications/<bundleId>.app`).
   Projects that were never launched don't appear there; an empty state points to Projects.
   - **Tile:** a rounded-square icon (the symbol on its tint) with the project name below it.
   - **Order:** most recently launched first.
   - **Running app:** its tile shows a small running dot. Tapping it means Show app.
   - **Tap:** launch the installed app.
   - **Long-press menu:** Open project, Edit icon, Stop (only while running), Delete app.
     - Delete app removes the installed bundle and its data container, after confirmation. It does not
       delete the project.
3. **Launch an installed app** (`GuestLauncher.launchInstalled(bundleId:projectID:)`).
   - It rebuilds `InstalledGuest` from the installed `LCAppInfo.plist`, without reinstalling or compiling.
   - It runs the same preflight as Build & Run: certificate, extension, sign-if-needed and
     `checkCodeSignature`.
   - The same one-guest rule applies: launching replaces the running guest.
   - Errors use the existing messages and actions, such as Import certificate.
   - A run record is written with `launch.source = "home"` and no build section.
   - Rebuild on the cover still works, because every tile has a project.
4. **Icon metadata.** `Project` gains `icon: {symbol: String, tint: AppTint}`.
   - `AppTint` is a fixed palette of 12 named colours, readable in both light and dark mode.
   - Decoding stays compatible with existing projects: a missing icon is derived from the project name,
     using a deterministic tint and a generic symbol (`app.fill`).
   - The guest build is unchanged.
   - **Agent tool `set_app_icon(symbol, tint)`.**
     - The symbol is validated with `UIImage(systemName:)`, injected so EditRunKit stays UIKit-free, and
       the tint against the palette. An invalid input becomes an error result.
     - The system prompt asks the agent to call it once when creating a new app.
   - **Edit icon sheet:** a searchable symbol grid of a curated set of about 150 symbols, the 12-colour
     palette, and a live preview.
5. **Cleanup.**
   - Deleting a project also deletes its installed app and data container. The confirmation text says so.
   - On launch, a one-time sweep deletes installed bundles in `Documents/Applications` whose bundle ID
     matches no project. These are orphans left by deletions before this change.

## Out of scope
- Real app icons in the guest bundle (asset catalogs), home-screen folders, drag reordering, widgets.
- Launching apps not built in OnDeviceSwift.

## Verification
- **Unit tests (EditRunKit):**
  - The installed-apps listing joins projects with installed bundles, orders them by last launch and
    excludes uninstalled projects.
  - Icon decode is backward compatible, and the derived default is deterministic.
  - `set_app_icon` validation covers a good symbol, an unknown symbol and a bad tint.
  - Deleting a project removes the bundle and the data container.
  - The orphan sweep removes only unmatched bundles.
  - The `launchInstalled` preflight produces the same failure outcomes as Build & Run.
- **Simulator:**
  - In e2e with the stub runtime: build two projects, switch to Apps, launch each from its tile, check
    that the second replaces the first, then Delete app and check that the tile is gone.
  - Screenshots of the grid, the long-press menu and the Edit icon sheet, in light and dark.
  - The agent's `set_app_icon` is covered by the scripted backend. No live API spend.
- **Device (Evan):**
  - Launch two apps from the Apps tab and time tap → first scene.
  - Back to the editor, then reopen from the tile.
  - Change an icon.
  - Delete an app.
  - Share all runs.
- **Done:** a docs/history/RESULTS.md section covering tap → first-scene time, the device verdict, and any orphan
  cleanup counts.
