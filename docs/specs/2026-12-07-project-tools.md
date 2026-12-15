# Project tools: code search, project notes, templates, checkpoints, share source

Owner: Evan. Created 2026-12-07. From the gap review, Evan picked "3 Project memory + templates", "4 Code search", "5 Version history" and "8 Share source". The parts are independent and ship together.

## 1. Code search (`grep_files`)
- **Tool:** `grep_files(pattern, file?, regex?: false, max_results?: 50)`.
  - It searches the project's `.swift` files and its text assets in `fileOrder`.
  - Matching is case-insensitive substring by default. With `regex` set, it uses `NSRegularExpression`; a regex over 200 characters, or an invalid one, is rejected.
  - It returns `File.swift:42: <line, trimmed to 200 chars>`, capped at 50 hits, with a "N more" note when there are more.
- **Prompt:** "Use grep_files to find symbols before editing large projects instead of reading every file."
- **Availability:** new chats only. The tool set is frozen per thread (s19), and that stays the rule.

## 2. Project notes (memory across chats)
- **Storage:** `<project>/agent/notes.md`. The build never sees it.
- **Tool:** `update_notes(contents)` replaces the whole file, capped at 4 KB, and rejects anything over the cap with a message.
- **Prompt:** "Keep project notes: the app's purpose, key decisions, data model, and anything the user asked you to remember. Update them at the end of a request when something durable changed. Never put secrets in them."
- **Delivery:** every request's composed user message (`AgentChatMessage.compose`) gains a `Project notes:` section when the file exists. The system prompt and tool prefix are unchanged, so prompt caching is intact.
- **User:** project ⋯ → **Notes** shows the file with Edit and Clear. Edits are saved for the next request. The sheet is locked while the agent runs.
- **Feed:** a log kind `updatedNotes` with the row "Updated project notes".

## 3. Starter templates
- `ProjectTemplate` becomes a set. Each template is 2–4 Swift files, idiomatic, HIG-compliant and built with SwiftData where it stores data.
  - **Blank:** today's template.
  - **List:** a SwiftData list with add, edit and delete, and a detail screen.
  - **Timer:** a countdown with start, pause and reset, and a big readout.
  - **Game:** a SpriteKit scene with a tap-to-play loop and a score.
- **New Project** shows a small template picker with a name and a one-line description for each. **New with Agent** keeps starting blank, because the agent writes its own code.
- Templates are test-built in the simulator gate.

## 4. Checkpoints (version history)
- **What a checkpoint holds:**
  - the Swift sources and `order.json`, as today;
  - `Assets/` and `Packages.resolved`, copied with `clonefile`, so unchanged assets cost no disk;
  - `meta.json`: `{date, kind: agent|manual|beforeRestore, label}`. `label` is the request's prompt excerpt (60 chars) or a name the user typed.
- **Taking them:** the agent takes one before each request (as today). The user takes one from project ⋯ → **Checkpoints** → **Save Checkpoint**, with an optional name.
- **Keeping them:** keep 30 agent checkpoints and 20 manual or before-restore ones. The oldest of each kind is pruned on its own cap.
- **Restore:** any checkpoint can be restored, and restoring doesn't delete it.
  - Before restoring, a `beforeRestore` checkpoint is taken automatically, so a restore can be undone.
  - The agent thread gets the existing undo note, adapted to "Restored checkpoint '<label>'", and its baseline hashes are reset, as undo does today.
  - Today's **Undo** stays, as a restore of the latest agent checkpoint.
- **UI:** project ⋯ → **Checkpoints** lists the newest first, with the date, kind icon and label. Tap one to see "N files differ" and **Restore**. Swipe to delete a manual checkpoint. The list is locked while the agent runs.

## 5. Share source
- Project ⋯ and the project row's context menu get **Share Source…**.
- **The zip, `<Name>-source.zip`:**
  - *included:* `*.swift`, `Assets/`, `Packages.resolved`, `notes.md` (from `agent/`), and a sanitized `project.json` holding the name, icon and template only;
  - *excluded:* `agent/` chats and checkpoints, `Attachments/`, build and launch records, the bundle ID and allowed domains.
- **Writing it:** reuse `ZipWriter` with an explicit entry list. Limits are 50 MB total, and symlinks are refused as in export.
- **Hand-off:** it goes to a temp file, then `ActivitySheet` (Save to Files, AirDrop and so on).

## Out of scope
- Importing a source zip as a new project. This is a likely follow-up.
- Diff views.
- Branching.
- Agent-authored templates.
- Notes shared across projects.

## Verification
- **Unit tests:**
  - grep: substring, regex, invalid regex, the hit cap, trimming, and the file filter;
  - notes: the cap, compose injection, the empty case, and that the prefix is unchanged;
  - templates: each one builds (gate);
  - checkpoints: kinds, both caps, a non-destructive restore, the beforeRestore checkpoint, an assets round-trip, and the undo path unchanged;
  - share: the included and excluded lists, the sanitized `project.json`, the limit, and a symlink refused.
- **Simulator:**
  - the agent e2e calls `grep_files` and `update_notes`;
  - a template e2e creates each template, builds it and runs it;
  - `-ui-demo` scenes (Notes, Checkpoints list, template picker), in light, dark and AX5.
- **Device (Evan):**
  - in a new chat, the agent writes notes, and a later new chat knows them;
  - restore an older checkpoint, then undo it via the before-restore checkpoint;
  - share source to Files and open the zip.
