# Plan: Stage 5, agent chat on existing projects

Spec (source of truth): `docs/specs/2026-12-03-agent-chat.md`. Format and conventions follow `docs/plans/2026-12-03-agent.md`, including its Orchestrator resolutions.

- Commit after every step.
- **[heavy-bg]** means run the command as `heavy <cmd>` with Bash `run_in_background`.
- Every code step gets a review dispatch before a later step depends on it. Bar: fix P0/P1 issues and anything a real user can hit; record the rest as accepted risks.
- Any step that touches persistence of the thread or snapshots, or the key, uses `review.security`.
- Tests run with `swift test --package-path host/EditRunKit`. The 356 existing tests stay green; no network and no real sleeps.

## Findings that shape the plan
1. **AgentRunner can't be reused as-is.** `execute(prompt:)` always replaces `messages` with the Stage 4 seed ("Build this iOS app…"). `messages` is private, and the runner does one run per instance.
   - Smallest change: one new entry point, `run(messages:prompt:)`, where the messages already end with the new user message. Also a read-only `messages` property and an `onCheckpoint` callback.
   - One runner per request keeps the caps per request for free (40 turns, 4 failed builds).
   - `run(prompt:)` and its seed stay unchanged, so the Stage 4 tests and the eval baseline are untouched.
2. **A stopped run can leave the thread invalid for the next request.** `runTools` returns `.failedBuilds`, `.buildUnavailable` or `.cancelled` before it appends the tool results. The thread then ends with a `tool_use` that has no `tool_result`, and the next request gets a 400.
   - Separately, `max_tokens` with no tool block and `refusal` leave a partial or refused assistant message at the end. A partial message can contain an unsigned thinking block.
   - So the runner needs a "close" step when it finishes.
3. **`JSONValue`'s Codable form doesn't keep key order** (it uses JSONEncoder/JSONDecoder rules). If `thread.json` went through Codable, opaque thinking blocks would no longer match the original exactly. The thread must be encoded through `JSONValue.serialized()` and decoded with the order-preserving parser, mapping `AgentMessage` ⇄ `JSONValue` by hand.
4. **A project's `agent/` folder is safe.** `ProjectStore.swiftFiles` is not recursive, the build copies files by `fileOrder` (`snapshotSources`), and `delete` removes the whole project folder. Snapshot `.swift` files therefore never reach the compiler.
5. **Caching needs no change to `ClaudeRequest`.** The third breakpoint is on the last block of the last message. Request 2 appends to a prefix that request 1's last turn wrote to the cache, and that prefix is within the 20-block lookback. This assumes request 2 starts within the 5-minute TTL; the live smoke checks it.

## Settled decisions
1. **The thread is always valid to send.** It strictly alternates roles, and every `tool_use` has a `tool_result`. New user text, the handmade-edit prefix and the undo note are merged into a trailing user message as extra text blocks, never sent as a second consecutive user message.
2. **When a request stops, the runner closes the thread:**
   - It answers every unanswered `tool_use` with the results it has so far, plus `is_error` "Not run: the request stopped." for the rest.
   - It drops a trailing assistant message whose stop reason was `refusal`, or `max_tokens` with no tool block. The request summary still records the outcome.
3. **Handmade-edit detection uses SHA-256 (CryptoKit)** over the UTF-8 file contents.
   - The baseline is stored in `thread.json` at the end of each request and after each undo. With no baseline, no prefix is added.
   - The prefix lists added, modified and deleted names in `fileOrder` order; deleted names are tagged "(deleted)".
4. **The system prompt gets the spec's one extra line** in `AgentPrompt.system`. The eval uses it too, which is harmless because eval projects also start from the template.
5. **"Thread input tokens"** means `input + cacheRead + cacheWrite` of the most recent turn: the current context size, not a running total. The New chat banner shows above 150,000.
6. **`AgentRunView` is retired.** New with Agent creates the project and opens the editor with the chat sheet presented, and the prompt is sent as the first message. `-agent-e2e` and the `agent-*` `-ui-demo` scenes move to the sheet.

## Step 1: Thread model and codec (implement, effort medium, `review.security`). Runs in parallel with 2 and 3.
**Files:** `EditRunKit/Agent/{AgentThread,AgentThreadCodec,AgentChatMessage,FileHashes}.swift`, and `AgentRunner.swift`, where only `AgentLogEntry.Kind` gains Codable.
- `AgentThread { schema: 1, model: String, messages: [AgentMessage], requests: [AgentRequestSummary], baselineHashes: [String: String]?, contextTokens: Int, nextSnapshot: Int }`.
- `AgentRequestSummary { index, prompt, firstMessageIndex, outcome, outcomeDetail?, usage, costUSD?, filesChanged: [String], log: [AgentLogEntry], startedAt, wallTimeSeconds }`.
- `AgentThreadCodec.encode/decode` go through `JSONValue` (finding 3). Unknown or malformed data throws a typed error.
- `AgentThread.appendingUserText(_:)` implements decision 1.
- `AgentChatMessage.compose(prompt:files:userChanged:)` builds the request text: the prefix, then the prompt, then the file list.
- `FileHashes.compute([name: contents])` and `FileHashes.changes(baseline:current:)` give the added, modified and deleted names.

**Failing tests first:**
- Round-trip with an opaque `thinking` block that has a `signature` and out-of-order keys. After re-encoding, `serialized()` is byte-identical.
- `toolUse` with `input: nil` and its `rawInput` round-trips.
- Appending to a thread whose last message is from the user merges, and appending after an assistant message adds a new message.
- The prefix text matches the spec's string exactly. No baseline or no changes means no prefix.
- Hash changes report added, modified and deleted files correctly. Reordering `fileOrder` alone is not a change.
- A corrupt `thread.json` throws and doesn't crash.

## Step 2: Snapshot store and `ProjectStore.replaceSources` (implement, effort medium, `review.security`). Runs in parallel with 1 and 3.
**Files:** `EditRunKit/Agent/AgentSnapshotStore.swift`, `ProjectStore.swift` (one new method), and tests.
- `AgentSnapshotStore(store:projectID:)`:
  - `take(n:) throws` copies every `fileOrder` file plus `order.json` into `agent/snapshots/<n>/`. It writes to `.tmp-<n>` and renames, so a crash never leaves a half-written snapshot.
  - `latest() -> Int?`, `restoreLatest() throws -> [String]` (it restores, then removes that snapshot) and `prune(keep: 5)`.
  - `removeAll()` is used by New chat.
- `ProjectStore.replaceSources(of:with: [(name, contents)])` writes the files, removes `.swift` files not in the list, then saves the manifest with the new `fileOrder` last. It validates every name with the existing `validateFileName` rules, so a tampered `order.json` can't escape the folder.

**Failing tests first (temp-directory store):**
- Snapshot, edit, add and delete files, then restore: the contents and `fileOrder` match exactly.
- Snapshots 1–7 pruned leave 3–7.
- Five consecutive undos step back one at a time; a sixth throws "nothing to undo".
- `order.json` containing `../x.swift` is rejected.
- A leftover `.tmp-*` is ignored and cleaned up.

## Step 3: AgentRunner seeded entry point and close-on-stop (implement, effort high, `review.concurrency`). Runs in parallel with 1 and 2.
**File:** `EditRunKit/Agent/AgentRunner.swift` and `AgentRunnerTests`.
- `public func run(messages: [AgentMessage], prompt: String) async` (plus a matching `start`). The last message must be from the user; otherwise the run ends `.apiError("invalid thread")` without calling the backend.
- `public private(set) var messages` is `@ObservationIgnored`, so reading it outside the runner doesn't trigger view updates.
- `onCheckpoint: @MainActor ([AgentMessage]) -> Void` is called after each tool-results message is appended, and once at finish after the close step (decision 2).
- The close step applies to both entry points. It changes Stage 4 message history only after a stop, never what gets sent.

**Failing tests first:**
- A seeded run sends the full prior thread, plus the new message, unchanged in its first request.
- After the 4th failed build, `messages.last` is a user message whose results answer every `tool_use` in the last assistant message. The backend still saw no later request.
- Cancel between two tool calls leaves the second answered with `is_error`.
- Refusal, and `max_tokens` with no tool block, drop the trailing assistant message.
- A checkpoint fires after each tool round and at finish, and every checkpoint is valid to send.
- Caps count per run: a seeded run with 39 earlier assistant messages still gets 40 turns.

## Step 4: `AgentChat` coordinator (implement, effort high, `review.security`). After 1, 2 and 3.
**File:** `EditRunKit/Agent/AgentChat.swift`, an `@MainActor @Observable` class, and its tests.
- **Inputs:** a project store and ID; a backend factory `(model) -> AgentBackend`; the builder; the clock; caps; and `persist` (default: atomic write to `agent/thread.json`).
- **`send(prompt)` runs one request:**
  1. Load or create the thread. A new thread's model comes from the argument and is fixed after that.
  2. Compute the hash changes against the baseline.
  3. Take snapshot n and prune.
  4. Append the composed message and run a fresh `AgentRunner` on the thread's model.
  5. Persist at every checkpoint.
  6. On finish: append the summary (with `filesChanged` taken from the log effects), set the baseline to the current hashes, update `contextTokens`, and persist.
- It exposes `currentRunner`, `isRunning`, `canUndo`, `thread` and `cancel()`.
- **`undo()`** is refused while a request runs. It calls `restoreLatest`, appends the spec's note through `appendingUserText`, resets the baseline and persists.
- **`newChat(model:)`** deletes `thread.json` and every snapshot.

**Failing tests first (ScriptedBackend, a fake builder and a temp store):**
- Every item in the spec's unit list:
  - thread persistence round-trip
  - a follow-up sends the full prior thread
  - handmade-edit detection and its prefix
  - snapshot, undo, restores files and `fileOrder`
  - the undo note is appended
  - pruning keeps the last 5 snapshots
  - the model is fixed per thread
  - per-request caps
- Request 2 uses the thread's model even when a different model is passed in.
- If the app dies between checkpoints, as simulated by a `persist` spy, the last saved thread is still valid to send.
- Undo while running is a no-op.

## Step 5: Host session, records and key (implement, effort medium, `review.security`). After 4.
**Files:**
- `host/Sources/Agent/AgentChatSession.swift`, which replaces `AgentRunSession`.
- `AgentKit.swift`: `makeChat(project:key:)` builds `ClaudeBackend` with the thread's model.
- `AgentRunRecord` gains an optional `threadRequest: Int?`; the schema stays 1.

**Details:**
- Each request writes its own `runs/<ts>-agent-<module>/` folder containing `progress.jsonl` and `agent.json`. The live stream text, the idle timer and `handOffLastBuild` on success are kept from Stage 4.
- Before `send`, the session calls the editor's `flush()`. After every file-write effect, at finish and after undo, it tells the editor to reload.
- The key is read per request from `KeychainKeyStore`. It is never placed in `AgentThread`, a summary or a record.
- TDD exception: host glue.

**Verification:**
- A sentinel test in EditRunKit: a thread and a record produced with the backend given `sk-ant-TEST-SENTINEL` contain no key bytes.
- Simulator build **[heavy-bg]**.

## Step 6: Chat sheet UI (implement.design, effort high). After 5.
**Files:**
- new `UI/AgentChatSheet.swift`
- `ProjectView.swift`: a sparkles toolbar button; the editor is read-only and Build is disabled while a request runs
- `ProjectEditorModel.swift`: `reload()`
- `ProjectListView.swift` and `EditorRootView.swift`: New with Agent opens the project with the sheet and the prompt auto-sent; the `agentRun` route and `AgentRunView` are removed, and `AgentLogView` rows are reused
- `UIDemo.swift`: scenes `agent-chat-empty`, `-running`, `-history`, `-banner` and `-failed`, re-pointing the existing `agent-*` scenes

**Sheet behaviour:**
- Medium and large detents.
- The header shows the thread's model and token count. The banner appears above 150K.
- History: each user message, its compact log (collapsed once complete) and its outcome.
- An input field and Send, which becomes Cancel while a request runs.
- A ⋯ menu with New chat and Undo agent changes, each with a confirmation. The Undo confirmation warns that handmade edits made since then are lost too.
- With no key, the button opens Settings.

TDD exception: UI. **Verification:** simulator screenshots of each scene in light and dark, posted for review.

## Step 7: `-agent-chat-e2e` harness (implement, effort medium). After 6.
**Files:** `host/Sources/AgentChatE2E.swift` (DEBUG), `EditRunKit/Agent/AgentChatE2EVerdict.swift` and its tests, `scripts/sim-agent-chat-e2e.sh`, and `-agent-e2e` re-pointed to the sheet path.

**Script (ScriptedBackend, real tools, real BuildService):**
1. Create the project. Request 1 writes the app and the build succeeds. Record the file hashes as H1.
2. Request 2 edits `ContentView.swift`, the build succeeds, and the handoff is logged.
3. Undo. The files must equal H1, with the same `fileOrder`.

The script then checks that the `ScriptedBackend` request log shows request 2 carrying request 1's messages.

**Failing verdict tests first:**
- fail if either request didn't succeed
- fail if the files after undo differ from H1
- fail if the undo note is missing from `thread.json`
- fail if request 2's first request lacks the earlier messages

**Verification:** `swift test`, the simulator build **[heavy-bg]**, `scripts/sim-agent-chat-e2e.sh` prints `AGENT CHAT E2E PASS`, and `scripts/sim-agent-e2e.sh` still passes.

## Step 8: Live two-request smoke (implement writes it at effort low; the orchestrator runs it). After 7.
**Files:** `AgentE2E.swift` gains `-agent-followup "<p2>"` for `-agent-live`; `scripts/sim-agent-live.sh` gains an optional second argument.

**Run (orchestrator only, once, on Haiku):**
```
AGENT_API_KEY="$ANTHROPIC_API_KEY" scripts/sim-agent-live.sh "a counter" "make the number bigger" -agent-model claude-haiku-5-5
```

**Pass:**
- Both requests succeed.
- Request 2's first turn has `cache_read_input_tokens > 0`.
- No 400 when request 1's thinking blocks are re-sent.
- The existing key grep over the outputs and `Documents` is clean.

Add the cost to the $5 tally.

## Step 9: Integration gate and device IPA (orchestrator)
- The full `swift test` run.
- Simulator build **[heavy-bg]**, then `sim-e2e.sh`, `sim-agent-e2e.sh` and `sim-agent-chat-e2e.sh`.
- Final `review.security` of `git diff <stage5-base>..HEAD`.
- `scripts/build-device-ipa.sh stage5` **[heavy-bg]**, then Drive and `leo_chat_post`.
- Evan's device steps, per the spec.

## Step 10: docs/history/RESULTS.md "Stage 5" (implement, effort low). After Evan's report.
It covers follow-up success, cost per follow-up, the cache share and the device verdict.

## Order and parallelism
- 1 ∥ 2 ∥ 3, then 4, then 5, then 6, then 7, then 8, then 9, then 10. The script half of step 8 can be written in parallel with step 7.
- Following the Stage 4 resolution 5 precedent, steps 1–4 can run as one sequential implement run with a commit per step, so no parallel worktrees are needed. Each step is still reviewed.
- Only step 2 touches `ProjectStore.swift`, and only step 3 touches the runner loop. Step 1 touches `AgentRunner.swift` only to make `AgentLogEntry.Kind` Codable; if 1 ∥ 3 run in separate worktrees, merge that one-line conformance first or move it to step 3.

## Risks
- **Thinking-block resend.** Re-sending earlier requests' opaque thinking blocks on the same model should be valid, because the thread is append-only and blocks are re-sent exactly. Findings 2 and 3 are the ways this could break, and steps 1 and 3 test both. The live smoke confirms it end to end.
- **Server-side fallbacks** (`fallbacks: "default"`) can serve a turn from another model. Its signed thinking would then sit in a thread fixed to the primary model. This was latent within a Stage 4 run, but a thread now carries it across requests.
  - Mitigation if it shows up: map a signature 400 to "Start a New chat".
  - Alternative: strip thinking blocks from completed earlier requests. The API allows omitting prior-turn thinking outside the current tool loop, but that breaks the "exactly as sent" wording in the spec and changes the cache prefix.
- **Cache TTL.** Follow-ups more than 5 minutes apart pay a full cache write on the thread. The cost per follow-up in docs/history/RESULTS.md shows how much.
- **A crash mid-request** leaves the files changed but no summary. The thread stays valid from its last checkpoint, and the snapshot still allows undo.
- **Thread size.** Every `write_file` keeps the full file contents in the thread, which can approach 600 KB at 150K tokens. The thread is rewritten atomically after every turn; this is acceptable at this scale.
- **Editor and agent race.** If the editor's autosave lands after the snapshot, a handmade edit leaks into the agent's request. Mitigations: `flush()` before the snapshot, a read-only editor while a request runs, and Build disabled.
- **Retiring `AgentRunView` touches Stage 4 surfaces** (`-agent-e2e` and the screenshot scenes). Step 7 re-runs them.

## Open questions
1. **Refusal handling.** The plan drops the refused assistant message and keeps the user's prompt in the thread. Should the refused prompt be dropped as well, so it can't trigger another refusal? The default is to keep it; the user can start a New chat.
2. **Undo after handmade edits** silently loses those edits. The plan warns about it in the confirmation. Evan may prefer that Undo be disabled when handmade changes are detected.
3. **Request-2 cache check.** Is "request 2's first turn has cache read > 0" enough for the spec's "reads the cached prefix"? An alternative is a cache-read share threshold, for example ≥ 80% of input.
## Orchestrator resolutions (2026-12-03)
1. **Refusal:** keep the user's prompt and drop only the refused assistant message (the default).
2. **Undo after handmade edits:** keep Undo enabled. The confirmation warns that handmade edits will be lost.
3. **Cache check in the live smoke:** request 2's first turn must have `cacheRead > 0` and `cacheRead >= 50%` of that turn's total input.
4. **Fallback risk:** map an API 400 whose body mentions a thinking-block signature to the outcome "Start a New chat". This goes in step 3 or step 4, with a test.
5. **Execution:** steps 1-4 run as one sequential implement run, with a commit per step. Step 1's `AgentLogEntry.Kind` Codable change stays in step 1. Each group of steps gets its review lens.
6. **Spend:** the $5 budget carries over from Stage 4 (about $0.005 used so far). Only the orchestrator runs step 8.
7. **Accepted risks after review round 2 (steps 1-4, cd47587).** All three are P2 and need tampered files or disk failures:
   - Decode validation accepts a user `tool_use` or an assistant `tool_result` when the IDs match. This only happens with a tampered file.
   - Cleanup after a failed persist runs after pruning, so on disk-full an older undo snapshot can be lost.
   - `newChat` resets the thread even if removing snapshots fails, which can leave stale snapshots undoable.
