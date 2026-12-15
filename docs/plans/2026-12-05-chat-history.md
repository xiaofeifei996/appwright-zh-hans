# Plan: Chat history per project (spec: docs/specs/2026-12-05-chat-history.md)

**Approach.** The swap happens entirely inside `AgentChat`, and its `threadURL` and snapshot root stay fixed. Archive and reopen only move files under `agent/` and then reset the in-memory state, so the registry, coordinator, Live Activity and deep links stay as they are. Each chat gets a stable `chatID` (a UUID kept in its meta). It names the archive folder, and the titler uses it to find the chat wherever it has moved.

Unit tests are run from `host/EditRunKit` with `swift test --filter <Suite>`. Host builds use `heavy scripts/build-host.sh`, run in the background.

## Steps

**1. Meta sidecar.** New file `EditRunKit/Sources/EditRunKit/Agent/AgentChatMeta.swift`.
- `struct AgentChatMeta: Codable, Equatable, Sendable { id: UUID; title: String?; titleSource: TitleSource?; createdAt: Date; updatedAt: Date; requestCount: Int }`
- `enum TitleSource: String, Codable { model, prompt, user }`
- `static func derived(from: AgentThread, id:, keeping: AgentChatMeta?) -> AgentChatMeta`:
  - `createdAt` is the first request's `startedAt`;
  - `updatedAt` is the last request's `startedAt + wallTime`;
  - `requestCount` is `requests.count`.
- `static func read(_ url:) -> AgentChatMeta?` returns nil when the file is missing, corrupt or has an unknown enum value. It never throws. `write` is atomic.
- Failing tests (`AgentChatMetaTests`): round-trip; missing file gives nil; corrupt file gives nil; `derived` keeps an existing title.

**2. Fallback title and sanitizer.** New file `Agent/ChatTitle.swift`, `enum ChatTitle`.
- `fallback(prompt:)` takes the first non-empty line, trimmed, and cuts it to ≤40 characters at a word boundary. A single word longer than 40 is hard-cut. An empty result becomes "Untitled Chat".
- `sanitize(modelOutput:)` strips quotes and punctuation, collapses whitespace and caps at 40 characters at a word boundary. It returns nil when nothing is left.
- `summaryText(of: AgentThread, request: 0)` returns the last assistant text block of request 0, from `firstMessageIndex` to the next request, or `outcomeDetail` if there is none. It is truncated to 1,000 characters.
- Failing tests (`ChatTitleTests`):
  - word-boundary cut, both sides of 40;
  - multi-line prompt;
  - punctuation and quotes stripped;
  - empty output gives nil.

**3. Titler protocol and generator.** New file `Agent/ChatTitling.swift`.
- `protocol ChatTitling: Sendable { func title(prompt: String, summary: String) async throws -> String }`
- `struct ChatTitleGenerator { model: (any ChatTitling)?; timeout: Duration = .seconds(10); sleep: @Sendable (Duration) async throws -> Void }`
- `func title(prompt:summary:) async -> (String, TitleSource)` races the model against `sleep(timeout)` in a task group. It returns `.model` when the model succeeds and the output survives `sanitize`. Otherwise (error, timeout, nil model or an empty sanitized title) it returns `(fallback, .prompt)`.
- Failing tests (`ChatTitleGeneratorTests`) use `FakeTitler` (returns, throws, or never returns) and an injected `sleep` that returns at once, so no test waits on a real clock:
  - success gives `.model`;
  - throw, timeout, nil model and junk output each give `.prompt`.

**4. Archive store: archive, reopen, delete, recovery.** New file `Agent/AgentChatArchive.swift`, `struct AgentChatArchive(store:, projectID:)`. Layout: `agent/{thread.json, meta.json, snapshots/}`, with archived chats under `agent/history/<id>/`.
- **Archive** (`archiveActive(thread:)`):
  1. Write `meta.json` into `history/.tmp-<id>/`.
  2. Move `thread.json` into it. This move is the commit point.
  3. Move `snapshots/`, remove the active `meta.json`, and rename `.tmp-<id>` to `<id>`.
- **Restore** (`restore(id:)`, which needs the active slot to be empty):
  1. Rename `history/<id>` to `agent/.restoring-<id>`. This rename is the commit point.
  2. Move its `thread.json`, `meta.json` and `snapshots/` into place.
  3. Remove the empty folder.
- **Delete** (`delete(id:)`): rename to `history/.trash-<id>`, then remove it.
- **Recovery** (`recover()`), run first by every operation and by `AgentChat.init`:
  - `.tmp-*` containing `thread.json`: move any leftover active snapshots in (only if no active `thread.json`), then finalize the rename.
  - `.tmp-*` without `thread.json`: delete it.
  - `.restoring-*`: if the active `thread.json` is absent, or came from this folder, finish the moves. If an active chat is present, rename the folder back to `history/<id>`.
  - `.trash-*`: delete it.
  - Recovery never removes a `thread.json`.
- `list() -> [AgentChatMeta]` reads only the meta files, sorted by `updatedAt` descending. A folder with no meta gets it derived from its `thread.json` and rewritten (a rare repair).
- `setTitle(id:, title:, source:)` looks in the active slot first, then `history/<id>`. A generated title never overwrites a `.user` one.
- Failing tests (`AgentChatArchiveTests`):
  - archive moves the thread, snapshots and meta;
  - restore puts them back byte-identical;
  - delete removes the chat;
  - a simulated crash after each step (built by laying out the intermediate tree by hand) is resolved by `recover()` with no chat lost, one test per step, parameterized;
  - `setTitle` respects `.user`.

**5. AgentChat integration.** Edit `AgentChat.swift`.
- `newChat` now settles any reloaded `pendingAsk` or `pendingPause` as cancelled (the same code path as `cancel()`).
  - If `thread.requests.isEmpty`, it deletes the files as it does today.
  - Otherwise it calls `archive.archiveActive`.
  - It then resets the in-memory state.
- New `reopen(id:)`:
  - Throws `.busy` while running.
  - Settles the active chat and archives it, or discards it if it has no requests.
  - Then runs `restore`, sets `thread = nil`, calls `load()` and recomputes `hasSnapshot`.
  - The frozen prefix, thinking settings and `nextSnapshot` return with `thread.json`.
- New `deleteArchived(id:)` and `rename(id:title:)`.
- New observable properties: `activeMeta: AgentChatMeta?` and `chatID`.
- `finishRequest` refreshes `agent/meta.json` through `derived(keeping:)`.
- An old project with no meta gets an id on its first meta write.
- Failing tests (`AgentChatHistoryTests`, using the existing test doubles):
  - New Chat archives; an empty chat isn't archived;
  - reopen swaps both chats with their snapshots, and undo after reopen restores A's files;
  - reopen is blocked with `.busy` while busy;
  - delete works;
  - a legacy `thread.json` with no meta still loads unchanged;
  - after reopen, the next `send` uses A's model and prefix.

**6. Foundation Models titler (host).**
- New file `host/Sources/Agent/FoundationModelsTitler.swift` holds `#if canImport(FoundationModels)` and `@available(iOS 26, *) struct FoundationModelsTitler: ChatTitling`.
  - It uses `LanguageModelSession(instructions: "Title this coding chat in 2–5 words, Title Case, no punctuation.")` and `respond(to:)`.
  - The input is the prompt (≤1,000 characters) plus the summary (≤1,000 characters), which keeps it well inside the model's context window.
- `enum ChatTitlerFactory { static func make() -> (any ChatTitling)? }` returns nil unless `#available(iOS 26, *)` and `SystemLanguageModel.default.availability == .available`.
- `host/project.yml`: add `- sdk: FoundationModels.framework` with `weak: true`, then regenerate the project.
- TDD exception: this is a platform adapter. It is verified by building and by Evan's device run.
- Verify: `heavy scripts/build-host.sh`, then `otool -L` on the app binary shows FoundationModels as `LC_LOAD_WEAK_DYLIB`.

**7. When titling triggers (session).** Edit `AgentChatSession.swift`.
- `Dependencies` gains `titleGenerator: ChatTitleGenerator`. It is wired in `AgentKit.swift` with `ChatTitlerFactory.make()`.
- Titling runs in an unstructured `Task` that captures `chatID`, so the title lands even if New Chat has already archived the chat. It is triggered:
  - in `complete()`, when `summary.index == 0` and `activeMeta?.title == nil`;
  - in `load()`, when the active chat has ≥1 request and no title (covers a kill mid-titling and pre-ship chats).
- Dedup with an in-flight set keyed by `chatID`.
- No unit test: this is glue. It is covered by the e2e in step 10.

**8. Session API for the UI.** Edit `AgentChatSession.swift`.
- Extract `resetTransientState()` from `newChat()`. Add `reopen(_ id:)`, `deleteChat(_ id:)`, `renameChat(_ id:, _ title:)`, and `chats: [AgentChatMeta]`, refreshed after each operation.
- `AgentChatRegistry`: no change. It stays keyed by project, with one session and one `AgentChat` per project.
- `previousRunner` and `stream` are reset on reopen, so the old chat's log isn't shown against A.
- Errors go to `lastError`. A thread that fails to decode after reopen sets `unusableReason`, as it does today.

**9. UI.** Verified by screenshot.
- New file `host/Sources/UI/AgentChatList.swift`, `struct AgentChatList`, presented as a sheet from the ⋯ menu at `AgentChatSheet.swift:201` via a new "Chats" item (`bubble.left.and.text.bubble.right`).
  - The current chat is in its own top section with a "Current" badge. It has no swipe-to-delete (New Chat is how you leave it).
  - Archived chats come below, newest first. Each row shows the title (or "Untitled Chat"), `Text(date, style: .relative)`-style relative date and "N requests".
  - Tap reopens and dismisses. Swipe-to-delete asks for confirmation ("Delete This Chat? Its conversation and undo history are removed. Your files stay as they are."). The long-press context menu offers Rename, which opens an alert with a TextField. Rename is also allowed on the current chat.
  - Reopen is disabled while running or asking, matching the menu.
- New Chat copy (`AgentChatSheet.swift:213-230`):
  - title: "Start a New Chat?"
  - message: "This chat is kept in Chats, so you can reopen it and keep going. Your files stay as they are."
- Banner (`:241`): no change to its behavior. Check that its copy doesn't say "deletes".

**10. `chatTitle` in the runs export.**
- `AgentRunRecord` gains optional `chatID: UUID?` and `chatTitle: String?`, encoded only when set. There is no schema bump; old readers ignore the new keys.
- `makeRecord(threadRequest:chatID:chatTitle:)`.
- In `complete()`, write `chatTitle = activeMeta?.title ?? ChatTitle.fallback(prompt)`. When the model title lands for request 0, the titling task rewrites that request's `agent.json` through the retained recorder. It never blocks `finish()`.
- Failing test (`AgentRunRecordTests`): `chatTitle` and `chatID` are encoded when set and absent when nil, and an old JSON file still decodes.

**11. Scripted sim e2e.**
- New scenario `-agent-chat-history-e2e` in `host/Sources/AgentChatHistoryE2E.swift`, using the same `ScriptedBackend`, real tools and real `BuildService` as `AgentChatE2E`. The verdict logic goes in `EditRunKit/.../AgentChatHistoryE2EVerdict.swift`.
- Phase 1:
  1. Chat A: request 1 writes `ContentView` and builds; request 2 edits it.
  2. New Chat, then chat B: one request edits another file.
  3. Write `PARKED`.
- The script kills and relaunches with `-agent-chat-history-e2e-resume`.
- Phase 2:
  1. Reopen A. A third request edits `ContentView` and builds.
  2. Undo, which must restore A's request-2 files.
  3. Check `session.chats`: two entries (A current, B archived), both titled. The sim has no Foundation Models, so expect `.prompt` titles unless it does.
  4. Check that A's `thread.json` request count is 3, that request 3's messages start with A's history, that `prefix` equals A's original, and that B's folder is intact.
  5. Write the JSON result and `DONE`.
- Failing tests first (`AgentChatHistoryE2EVerdictTests`): `evaluate` fails on each missing condition and passes on a good observation.
- Append the scenario to `scripts/sim-agent-chat-e2e.sh` with its own Python verdict block ("AGENT CHAT HISTORY E2E PASS"). Results go to `work/dist/sim-runs/agent-chat-history-e2e/`.
- Verify: `heavy scripts/build-host.sh && heavy scripts/sim-agent-chat-e2e.sh`. Shut down any sim booted for the run.

**12. `-ui-demo` scenes.**
- Add these cases to `UIDemo.swift`:
  - `agent-chats`: the current chat plus 4 archived chats, with mixed titles, one untitled and relative dates seeded through an injected clock;
  - `agent-chats-rename`: the rename alert;
  - `agent-chats-delete`: the delete confirmation;
  - `agent-newchat-confirm`: the new copy.
- Seed through `AgentChatArchive` in the scratch store, so the screenshot exercises the real storage.
- New `scripts/sim-agent-chats-screens.sh`, modeled on `sim-agent-ask-screens.sh`, captures light and dark.
- Verify: run that script, then post the PNGs to Evan via `leo_chat_post`.

**13. Integration gate.** Full `swift test` in EditRunKit, both sim e2e scenarios, the screenshot sweep, then a fresh-context `review.concurrency` dispatch, since this is data-integrity sensitive.

## Spec ambiguities and proposed resolutions
1. **Rename `titleSource`.** The spec allows only `model|prompt`. Add `user` so a rename isn't overwritten by a late model title.
2. **Deleting the current chat.** Not allowed from the list; New Chat archives it instead. This avoids an empty-active edge case.
3. **Archiving mid-ask or mid-pause.** Settle it as cancelled first, the same as `cancel()`, so archived chats never hold a `pendingRequest` (which would resume against files B has since changed).
4. **"Empty chat".** Means `requests.isEmpty` after settling. It is deleted, as New Chat does today.
5. **"Agent's final summary".** Means the last assistant text of request 0, falling back to `outcomeDetail`.
6. **`chatTitle` for the first request.** Written as the fallback first, then patched when the model title lands.
7. **Pre-ship active chats.** Titled on first load after update. The spec's out-of-scope line covers only chats with no history.

## Risks
- **Undo across chats.** Undo right after reopening A restores A's pre-request snapshot, which also discards B's changes to the same files. This matches today's semantics ("edits you made since are lost too"). I propose adding "including changes from other chats" to the Undo confirmation, which is a one-line copy change. Flag it to Evan.
- **Changed files after reopen.** B's file changes show up as "user changed" files in A's next prompt. That is correct behavior, but the e2e should assert it.
- **Snapshot disk use.** Each archived chat holds up to 5 full-project snapshots. Accept for now; trimming is a follow-up.
- **Linking.** Weak linking needs the iOS 26 SDK on the build host. Without `weak: true`, the app crashes at launch on iOS 17–25. Step 6 verifies the load command.
- **Foundation Models behavior.** Guardrail refusals and first-load latency are handled by the timeout and fallback. The 10 s timeout is a guess; tune it on device.
- **Cross-volume moves.** All moves stay inside `agent/` on one volume, so renames are atomic. `moveItem` across directories is the only primitive used, with no copy-then-delete.
- **Concurrency.** The titling task and `setTitle` race with New Chat and reopen. Both run on the main actor, and the lookup by `chatID` makes the order irrelevant. The reviewer should confirm.
- **Corrupt `meta.json`.** Read as nil and repaired from the thread. A corrupt archived `thread.json` would show a row that fails on reopen. It surfaces as `unusableReason` and can be deleted from the list.
   2:59  status   idle
   3:03  status   closed

## Orchestrator resolutions (2026-12-05)
- Ambiguities 1–7 are accepted as proposed. `titleSource` gains `user`; the current chat can't be deleted from the list; a chat is settled as cancelled before it's archived.
- Undo confirmation: add "including changes made in other chats" to its copy.
- Step 13: the review goes to `review.concurrency`.
