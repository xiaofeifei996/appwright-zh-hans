# Stage 3: edit→run loop

Owner: Evan. Created 2026-12-02. Builds on spikes 1, 2a and 2b (`docs/history/RESULTS.md`, all GO).

## Goal
On the iPhone, edit a small multi-file SwiftUI project in-app, tap **Build & Run**, and see
it running in LiveContainer, again and again, with no app restart between edits.

## Decisions (Evan, 2026-12-02)
- In-app editor built on **Runestone** (MIT; Tree-sitter Swift highlighting, line numbers).
- A **project list**: create, rename and delete projects. Each project holds several `.swift` files.
- One **Build & Run** button. Errors show inline. On success the build is handed to
  LiveContainer, and Launch fires automatically when our app is foregrounded again.
  The target is 1 tap per iteration.
- **Fixed bundle ID per project.** If LiveContainer's Replace prompt turns out to be real
  friction, switch to per-build IDs and clean up old installs.

## Gate 0: repeated compiles in one process (do first)
Today the app allows one compile per process. Research (2026-12-02, explore.deep) found no
hard blocker:
- Never pass `-Xllvm`, `-mllvm` or `-print-stats`.
- Keep `initializeSwiftModules()` and the fatal handler `call_once`.
- Record lld's `canRunAgain` and refuse further links when it is false.

Unknowns: Swift-side SIL pass statics, the state of Apple's closed in-process macro plugin
server across sessions, and footprint growth.
- **Test:** compile and link the `macros` sample 10 times in one process, on the simulator
  and then on the device.
- **Pass:** byte-identical `out` each run (after stripping the code signature), no crash,
  and phys_footprint after each run within 50 MB of run 2.
- **Fail:** fall back to "one build per launch". After each build the app calls `exit(0)` and
  posts a local notification to reopen it. Report to Evan before building the rest on that
  fallback.

## Components
1. **Project store:** `Documents/Projects/<uuid>/`.
   - `project.json` holds name, bundle ID (`studio.blackpaw.guest.p<short-uuid>`), display
     name, and a file order list.
   - The `.swift` files sit beside `project.json`.
   - New projects come from a "SwiftUI App" template with two files (`App.swift`, `ContentView.swift`).
   - Supports create, rename and delete for projects and for files.
2. **Editor UI:** project list → project screen (file list plus a Runestone editor) → Build &
   Run in the toolbar. Autosave on edit and before each build.
3. **Build pipeline:** one whole-module frontend invocation over all project files
   (`-wmo`, module name derived from the project), then link, package and serve. Keep the
   existing flags from spike 2b (`-headerpad_max_install_names`, macros plugin flags).
   The host stays locked to one build at a time.
4. **Diagnostics:**
   - Parse the frontend's `file:line:col: error|warning: msg` output.
   - Show the errors in a list. Tap one to jump to it in the editor.
   - Runestone underlines or highlights the line.
   - On failure, nothing is handed off.
5. **Run handoff:** reuse `IPAServer` and the `livecontainer://install` path. Arm "auto-launch
   pending" for the build's bundle ID. On the next `scenePhase == .active`, within a
   60-second window, open `livecontainer-launch?bundle-name=<id>.app` and clear the flag.
   Log every step.
6. **Status:**
   - A compact build log (time per phase: frontend, link, package, serve).
   - The last result per project.
   - Per-run footprint delta.

## Out of scope
- Autocomplete and SourceKit.
- Assets, resources and packages: only `.swift` files.
- The agent, the module cache, and iCloud/Files sync.
- A loader of our own.

## Verification
- **Simulator:** create a project, edit it, build. Break it on purpose and check the error
  is shown inline. Fix it and build again, 5 or more times in one process. LiveContainer
  isn't available there, so check the handoff URL in the log only.
- **Device (Evan, LiveContainer nightly 2026-11-27 or later):**
  1. Install the IPA via Drive.
  2. Create a project, Build & Run, and edit the text. Repeat 5 times.
  3. Report taps per iteration, whether a Replace prompt appears, and whether auto-launch
     fires.
  4. Send "Share all runs".
- **Done:** a docs/history/RESULTS.md "Stage 3" section with taps per iteration, per-iteration time
  (edit → guest UI), footprint over 10 builds, and the bundle-ID mode verdict.
