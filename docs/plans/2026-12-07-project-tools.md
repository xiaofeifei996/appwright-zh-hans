# Plan: Project tools (grep_files, notes, templates, checkpoints, share source)

Spec: `docs/specs/2026-12-07-project-tools.md`, which is the source of truth. Repo: `<repo>`.
Paths: `EditRunKit/` means `host/EditRunKit/Sources/EditRunKit/`, and `Tests/` means `host/EditRunKit/Tests/EditRunKitTests/`. Host UI lives in `host/Sources/UI/`.

## Conventions for every step
- **Unit tests:** `cd host/EditRunKit && swift test --filter <Suite>` (targeted runs only during implementation).
- **Host and simulator builds:** build and install the Debug app the way the existing `scripts/sim-*.sh` expect (`work/sim-udid`, bundle `studio.blackpaw.appwright`). Wrap xcodebuild in `heavy` and run it as a background command.
- **TDD exception:** SwiftUI views, sheets, menus and `-ui-demo` scenes. Verify them with screenshot scripts, and note the exception in the commit body.
- **Commits:** one logical commit per step, using conventional types. Each part is its own series, so a part can be reviewed and reverted alone.
- **Order:** parts 1, 2, 3 and 4 are independent. Part 5 goes last because it reads `agent/notes.md` (part 2) and `Project.template` (part 3).

---

## Part 1: `grep_files`

**1.1 Pure search engine** (`feat: GrepFiles search engine`)
- New file `EditRunKit/Agent/GrepFiles.swift`.
  - Signature: `enum GrepFiles { static func search(_ q: GrepQuery, in files: [GrepSource]) -> GrepResult }`.
  - `GrepQuery {pattern, file: String?, isRegex, maxResults}`, `GrepSource {name, text}`, and `GrepResult {hits: [String], overflow: Int}`, with `render() -> String`.
- Behaviour:
  - Matching is case-insensitive substring by default, or `NSRegularExpression` with `.caseInsensitive`.
  - Line numbers are 1-based. Each line is whitespace-trimmed, then cut to 200 characters.
  - Hits follow `fileOrder` order, then asset order.
  - `maxResults` is clamped to 1…50, and the output ends with a "N more matches" note.
- Failing tests first, in `Tests/Agent/GrepFilesTests.swift`:
  - substring is case-insensitive;
  - regex matches;
  - the `file` filter limits the search to one file, and an unknown file gives a clear error;
  - the 50-hit cap and the "N more" count;
  - a 500-character line is cut to 200;
  - the output format is exactly `File.swift:42: <line>`.

**1.2 Validation** (`feat: validate grep_files arguments`)
- `AgentTools.swift`:
  - add the constant and a `definitions` entry (:71) with the JSON schema `pattern` (required), `file`, `regex` (default false) and `max_results` (default 50);
  - add `ToolCall.grepFiles(GrepQuery)`;
  - add a `ToolValidator.validate` case (:199).
- Validation rules:
  - reject an empty pattern;
  - reject a regex pattern over 200 characters;
  - reject a regex that does not compile (try `NSRegularExpression` at validation time);
  - reject `max_results` outside 1…50, or clamp it. Pick one, and the test pins it.
- Failing tests in `Tests/Agent/ToolValidatorTests.swift`: a valid call; a missing pattern; a 201-character regex is rejected; `"(["` is rejected as an invalid regex; the defaults are applied.

**1.3 Execute** (`feat: run grep_files against project sources and text assets`)
- `ProjectToolExecutor.run` (:96): build the `[GrepSource]` from the project's `fileOrder` Swift files, plus the text assets in `assetOrder`.
  - A text asset has a UTF-8-decodable text extension (txt, md, json, csv, strings, plist, xml) and is at most 1 MB. Skip binaries silently.
  - The call is read-only and has no side effects.
- Logging: if `AgentLogPresentation` (:268) needs a row per tool, reuse the `read_file` and `list_files` pattern. Do not add a new log kind unless the presentation switch forces one.
- Failing tests in `Tests/Agent/ProjectToolExecutorTests.swift`:
  - it finds a symbol across two Swift files;
  - it finds text in a `.json` asset;
  - it skips a PNG asset;
  - its output matches `GrepFiles.render`.

**1.4 Prompt and frozen prefix** (`feat: advertise grep_files to new chats`)
- `AgentPrompt.swift`: add the spec's sentence to the tool rules.
- Failing tests in `Tests/Agent/AgentPrefixTests.swift`:
  - a new thread's prefix includes `grep_files`;
  - a thread whose prefix was frozen before this change keeps its old tool list and prompt. Use a stored `AgentPrefix` fixture or the pre-change value, following the s19 tests.

**1.5 Agent e2e** (`test: agent e2e calls grep_files`)
- `host/Sources/AgentE2E.swift`: add a scripted `grep_files` call before the existing edit, and assert that the tool result has a `File.swift:N:` hit.
- Verify with `scripts/sim-agent-e2e.sh`, which must pass.

---

## Part 2: Project notes

**2.1 Notes store** (`feat: ProjectNotes store`)
- New file `EditRunKit/Agent/ProjectNotes.swift`.
  - `struct ProjectNotes { init(projectDir:); func read() -> String?; func write(_:) throws; func clear() throws; static let maxBytes = 4096 }`.
  - It writes `<project>/agent/notes.md` atomically.
  - Empty or whitespace-only contents count as a clear, which removes the file.
  - Contents over the cap throw `ProjectNotes.Error.tooLarge(bytes)` with a user-facing message.
- Failing tests in `Tests/Agent/ProjectNotesTests.swift`:
  - a round trip;
  - exactly 4096 UTF-8 bytes is accepted and 4097 is rejected. Use a multibyte string so the test counts bytes, not characters;
  - clearing removes the file;
  - `read()` is nil when the file is missing;
  - the build never sees the file: `fileOrder` and the build input list are unchanged after a write. Use the existing build-inputs helper or a `ProjectStore` load.

**2.2 `update_notes` tool** (`feat: update_notes agent tool`)
- `AgentTools.swift`: add a definition and `ToolCall.updateNotes(String)`. The validator rejects contents over 4096 bytes with the spec's message.
- `ProjectToolExecutor`: write through `ProjectNotes` and return the effect `updatedNotes`.
- `AgentLogEntry.Kind`: add `updatedNotes` (next to `renamedApp` at :35).
  - Wire it the way `renamedApp` is wired: `AgentLogPresentation.swift:189` and :268 for the row text "Updated project notes", `AgentRunFiles.swift:60` for the summary, and `AgentRunner+Tools.swift:207` to append the entry.
- Failing tests in `Tests/Agent/UpdateNotesToolTests.swift`, modelled on `RenameAppToolTests`:
  - the validator rejects contents over the cap;
  - the executor writes the file;
  - the log entry and its row text;
  - the entry survives `Codable` (thread persistence).

**2.3 Compose injection** (`feat: inject project notes into each request`)
- `AgentChatMessage.compose` (:10) gains a `notes: String?` parameter. When notes are non-empty it appends a `Project notes:` section; the section's placement is pinned by a test.
- Every call site in `AgentChat` reads `ProjectNotes(projectDir).read()` fresh for each request, so the user's sheet edits apply to the next request.
- Failing tests in `Tests/Agent/AgentChatMessageTests.swift`:
  - the section is present when notes exist;
  - no section when notes are nil or empty;
  - the existing compose output is byte-identical without notes.
- Failing test in `AgentPrefixTests`: the prefix (system prompt and tools) is identical with and without a notes file. This proves caching is intact.

**2.4 Prompt** (`feat: notes rule in agent prompt`)
- `AgentPrompt.swift`: add the spec's notes sentence.
- Test: a new thread's prefix contains `update_notes`, and old frozen threads do not.

**2.5 Notes sheet (UI, TDD exception)** (`feat: project Notes sheet`)
- `ProjectView.swift`: add **Notes** to the ⋯ menu (:193) and a new presentation case.
- New file `host/Sources/UI/ProjectNotesSheet.swift`: shows the text, an **Edit** mode with a `TextEditor` and a byte counter, **Save**, and **Clear** with a confirmation.
  - Edit, Save and Clear are disabled, with a banner, while the agent is running. Reuse the agent-running state that `ProjectView` already observes.
- `-ui-demo`: add a `projectNotes` scene to `UIDemo.swift` (:27, wired at :197), seeded with notes, in both the filled state and the agent-running locked state.
- Verify with the new script `scripts/sim-project-tools-screens.sh` (copy `sim-agent-feed-screens.sh`) in light, dark and AX5. Also check the feed row in `sim-agent-feed-screens.sh` after adding an `updatedNotes` row to `AgentChatDemo.swift` (near :208).

**2.6 Agent e2e** (`test: agent e2e writes and recalls notes`)
- `AgentE2E.swift`: thread A calls `update_notes`. Then start a new thread B and assert that B's first composed user message contains `Project notes:` and the text. Also assert the feed row.
- Verify with `scripts/sim-agent-e2e.sh`.

---

## Part 3: Starter templates

**3.1 Template model** (`feat: ProjectTemplate set`)
- `Project.swift` (:112): replace the static `files` with `enum ProjectTemplate: String, Codable, CaseIterable { blank, list, timer, game }`, giving each case `name`, `summary` and `files: [(name, contents)]`. Put each template's sources in its own file under `EditRunKit/Project/Templates/` (for example `ListTemplate.swift`) so files stay small.
  - `blank` is today's template, byte for byte.
  - `list` uses SwiftData `@Model`, `List` with add, edit (sheet) and delete (swipe), and a detail screen.
  - `timer` has a countdown with start, pause and reset and a big monospaced readout.
  - `game` is a SpriteKit `SKScene` in a `SpriteView`, with a tap-to-play loop and a score.
- `Project` gains `template: ProjectTemplate?`, decoded with `decodeIfPresent`, so legacy projects stay nil.
- `ProjectStore.create` (:28) gains `template: ProjectTemplate = .blank`. **New with Agent** keeps passing `.blank`.
- Failing tests:
  - `Tests/ProjectTemplateTests.swift`: every template has 2–4 files, unique valid `.swift` names, exactly one `@main`, non-empty contents, and `blank` equals the legacy contents;
  - `Tests/ProjectStoreTests.swift`: `create(template: .timer)` writes the timer files in order and persists `template`;
  - a legacy `project.json` without the key still decodes.

**3.2 Template e2e (simulator gate)** (`test: template e2e builds and runs every template`)
- `host/Sources/TemplateE2E.swift`, behind the `-template-e2e` launch argument and modelled on the `-e2e` driver. For each `ProjectTemplate.allCases` it creates a project, builds it, runs it, and asserts that the guest launched and did not crash. It writes `work/dist/sim-runs/template-e2e/result.json`.
- New script `scripts/sim-template-e2e.sh` (copy `sim-e2e.sh`), which checks all four templates pass.
- This is the spec's "test-built in the gate". It must pass before Part 3 merges.

**3.3 Template picker (UI, TDD exception)** (`feat: New Project template picker`)
- `ProjectListView.swift`: the **New Project** alert (:186, :216, :224) becomes a small sheet with a name field and a template list (name plus one-line summary, `.blank` selected by default), with Create and Cancel.
  - Automatic naming behaves as today.
  - **New with Agent** (:264) is unchanged.
- `-ui-demo`: add a `templatePicker` scene and add it to `sim-project-tools-screens.sh` in light, dark and AX5.
- Also re-run `scripts/sim-home-e2e.sh` in case it drives the old alert. Update its driver if it does.

---

## Part 4: Checkpoints

**4.1 Checkpoint metadata and kinds** (`feat: checkpoint meta and kinds`)
- `AgentSnapshotStore.swift`: keep the type, or rename it to `CheckpointStore` with a typealias for the existing call sites. Keep the layout `agent/snapshots/<n>/`.
- Add `CheckpointMeta {date, kind: agent|manual|beforeRestore, label}`, written as `meta.json`, and `struct Checkpoint {id, meta}`.
- Add `list() -> [Checkpoint]`, newest first. A legacy directory without `meta.json` counts as `.agent` with an empty label and its directory modification date.
- IDs come from the store as the highest existing ID plus one, so manual checkpoints need no thread. Keep the overflow guard (`snapshotCounterExhausted`).
- `take(kind:label:)`: an agent label is the prompt excerpt cut to 60 characters.
- Failing tests in `Tests/Agent/AgentSnapshotStoreTests.swift`: meta round trip; listing order; a legacy directory listed as agent; the label cut to 60 characters.

**4.2 Assets and Packages.resolved** (`feat: checkpoints include Assets and Packages.resolved via clonefile`)
- Copy `Assets/` file by file with `clonefile(src, dst, CLONE_NOFOLLOW)` (pattern from `GuestInstaller+Pristine.swift:72`). Fall back to a copy on `ENOTSUP`/`EXDEV`. Refuse symlinks with `lstat`.
- Store `assetOrder` (and the package list if it lives in `project.json`) in `meta.json` or a sidecar file. Confirm which `project.json` fields `Packages.resolved` depends on.
- Failing tests:
  - assets round-trip: take a checkpoint, mutate, add and delete an asset, restore, and get the original bytes and order back;
  - `Packages.resolved` round-trips;
  - a symlink in `Assets/` makes `take` throw and leaves no `.tmp-*` directory.

**4.3 Pruning by kind** (`feat: per-kind checkpoint caps`)
- `prune()` keeps 30 `.agent` checkpoints and 20 checkpoints across `.manual` and `.beforeRestore`, each cap dropping its own oldest.
- `AgentChat.snapshotsKept = 5` (:37, :231) becomes the agent cap of 30.
- Failing tests:
  - 31 agent checkpoints prune to 30 and keep every manual one;
  - 21 manual or before-restore checkpoints prune to 20 and keep every agent one.

**4.4 Non-destructive restore** (`feat: restore any checkpoint, guarded by beforeRestore`)
- Add `restore(id:) throws -> RestoreResult` with `{label, restoredHashes}`. It first takes a `.beforeRestore` checkpoint labelled "Before restoring '<label>'".
  - It validates the whole checkpoint before touching the project, as `restoreLatest` does today (:52–68).
  - It then replaces sources, `Assets/` and `Packages.resolved`, and keeps the restored checkpoint.
- Add `diffCount(id:) -> Int` for "N files differ", comparing hashes over sources, assets and `Packages.resolved`.
- `AgentChat`: add `restoreCheckpoint(id:)`. It appends the undo note adapted to "Restored checkpoint '<label>'" and resets `baselineHashes`, the same way undo does at :517–526.
- Undo stays a restore of the latest agent checkpoint, with today's semantics. See Risks.
- Failing tests:
  - restore keeps the checkpoint;
  - restore creates exactly one `beforeRestore` checkpoint with the pre-restore files;
  - restoring that `beforeRestore` checkpoint gets the pre-restore state back;
  - the thread gets the note text and its baseline hashes match the restored files;
  - `diffCount` is correct;
  - all existing undo tests still pass unchanged, which pins "undo path unchanged".

**4.5 Manual checkpoints and the agent's per-request checkpoint** (`feat: manual checkpoints; agent label`)
- The `AgentChat` per-request snapshot (:223–231) passes `kind: .agent` and a label built from the prompt excerpt.
- Add `saveCheckpoint(name:)`. An empty name falls back to a date label.
- Add `delete(id:)`, allowed only for `.manual`. The spec only allows swiping manual checkpoints.
- Failing tests: the agent checkpoint label comes from the prompt; a manual checkpoint is saved with its name; deleting an agent checkpoint throws.

**4.6 Checkpoints UI (TDD exception)** (`feat: Checkpoints sheet`)
- ⋯ menu → **Checkpoints**, in the new file `host/Sources/UI/CheckpointsSheet.swift`.
  - The list is newest first, showing the date, a kind SF Symbol and the label.
  - **Save Checkpoint** opens a dialog with an optional name.
  - The detail view shows "N files differ" and **Restore**, with a confirmation.
  - Swipe-to-delete appears only on manual checkpoints.
  - The whole sheet is locked while the agent runs.
- `-ui-demo`: add a `checkpoints` scene with a mixed-kind fixture and a locked variant. Add it to `sim-project-tools-screens.sh`.
- Re-run `scripts/sim-agent-e2e.sh` and `scripts/sim-agent-chat-e2e.sh`, because both use undo and snapshots.

---

## Part 5: Share source

**5.1 Source archive entries** (`feat: SourceArchive entry list`)
- New file `EditRunKit/Support/Zip/SourceArchive.swift`.
  - `static func entries(project: Project, dir: URL) throws -> [ZipWriter.Entry]` and `static func write(project:dir:to:) throws`.
  - Add `ZipLimits.source` with a 50 MB total.
- Entries sit under `<Name>/`:
  - every `fileOrder` `.swift` file;
  - `Assets/`, walked with `BundleZipEntries.entries(of:under:limits:)`, which already refuses symlinks, hard links and special files;
  - `Packages.resolved`;
  - `notes.md`, if present;
  - `project.json` encoded from a new `SharedProjectManifest {name, icon, template}`.
- Everything else is excluded by construction, because the list is explicit.
- Failing tests in `Tests/Support/SourceArchiveTests.swift`:
  - the exact set of included paths for a fixture project that has `agent/` chats and snapshots, `Attachments/`, `last-launch.json`, `.build/`, a bundle ID and allowed domains;
  - the decoded `project.json` has exactly three keys;
  - over 50 MB throws the total-size error;
  - a symlink in `Assets/` throws with message "the project contains a symbolic link";
  - the file name `<Name>-source.zip` is sanitized when the name contains `/` or `:`.

**5.2 Share hand-off (UI, TDD exception)** (`feat: Share Source… from project menu and row`)
- Add **Share Source…** to the `ProjectView` ⋯ menu and to the `ProjectListView` context menu (:161–165).
- Write the zip off the main actor to `FileManager.temporaryDirectory/share-<uuid>/<Name>-source.zip`.
- Present `ActivitySheet(items: [url])`, following the `DeveloperToolsSection.swift:88` pattern. Remove the temp directory in `onFinish`.
- Errors appear in the existing alert style.
- Verify with a sim smoke run: extend `scripts/sim-export-e2e.sh`, or add a `-share-source-e2e` hook, to write the zip for a template project and unzip it with `unzip -l` to check the listing.

---

## Integration gate (orchestrator, once, before merge)
1. Check `uptime`. If the load is above 30, run only the targeted checks and defer the rest.
2. Run the full EditRunKit suite (`heavy swift test`, in the background), then the host Debug build under `heavy`.
3. Simulator: `sim-agent-e2e.sh`, `sim-agent-chat-e2e.sh`, `sim-e2e.sh`, `sim-template-e2e.sh` (new), `sim-home-e2e.sh` and `sim-export-e2e.sh`.
4. Screens: `sim-project-tools-screens.sh` (new: notes, checkpoints and template picker in light, dark and AX5) and `sim-agent-feed-screens.sh`. Post the PNGs to Evan.
5. Clean up every simulator UDID booted.
6. Get a fresh-context `review` of each part's commit range. Part 4 restores and deletes files, so it goes to `review.concurrency` for data integrity.
7. Device retest items (Evan, batched) go to `work/dist/` with the retest list.

## Risks/open questions
- **Undo semantics:** does Undo still delete the agent checkpoint it consumes, as `restoreLatest` does today, and skip the `beforeRestore` checkpoint? The plan keeps today's behaviour exactly, because the spec says "undo path unchanged". Confirm.
- **The 20 cap:** it is ambiguous whether 20 is shared by manual and before-restore checkpoints or applies to each. The plan uses one shared cap of 20.
- **SwiftData and SpriteKit in the guest:** `@Model` macro expansion and SpriteKit framework linking on device aren't proven. `sim-template-e2e` will surface it. If either fails, that template needs a decision, not a workaround.
- **`Packages.resolved` restore:** if packages are also listed in `project.json`, restoring only `Packages.resolved` could leave the two out of sync. Step 4.2 must confirm this and checkpoint both.
- **Picker regression:** replacing the New Project alert with a sheet may break `sim-home-e2e` or other drivers that tap the alert.
- **"Text assets" for grep:** the extension list and the 1 MB cap are my choice; the spec doesn't define them.
- **Frozen-prefix test:** step 1.4 assumes `AgentPrefix` stores the tool definitions. If it stores only a version, the test has to pin the version-to-tool mapping instead.

## Resolved (orchestrator)
- Undo: keep today's semantics exactly (consumes the latest agent checkpoint, no beforeRestore).
- The 20 cap is shared by manual + beforeRestore, per spec.
- Text assets for grep: the listed extensions, ≤1 MB, accepted.
- If a template fails to build on device-like sim (SwiftData/SpriteKit), stop and report; don't work around.
