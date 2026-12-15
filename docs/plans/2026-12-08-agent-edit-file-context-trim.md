# Plan: agent edit_file, richer build errors, and context trimming

Specs (source of truth): `docs/specs/2026-12-08-agent-edit-file.md` (EF) and `docs/specs/2026-12-08-agent-context-trim.md` (CT). Suggested path: `docs/plans/2026-12-08-agent-edit-file-context-trim.md`.
Unit tests: `cd host/EditRunKit && swift test --filter <Suite>`. Run only targeted suites during the steps; the full suite runs once at the gate. Make no live API calls. Paths below are relative to `host/EditRunKit/Sources/EditRunKit/Agent/` (abbreviated `A/`) unless they say otherwise.

## Decisions

**D1. Changing earlier tool_use inputs or tool_result text is not safe while thinking blocks follow it. Removing those thinking blocks makes it safe.**
- On Opus 5.5, Sonnet 5.5 and Haiku 5.5, a change to an earlier message invalidates every later thinking block. With `prefix_mismatch_behavior` unset, the request may get a 400, or the failing blocks may reach the model silently.
- Sources:
  - https://platform.claude.com/docs/en/build-with-claude/preserved-thinking/prefix-checks — "Changing, inserting, moving, or deleting an earlier message counts, whatever its role." The 5.5 models are on its list.
  - The same page allows dropping a leading run of thinking blocks: "you can leave out the oldest, the newest, or all of them, but not one in between."
- **Consequence for code we already ship:** WebHistoryCompactor, AttachmentHistoryCompactor and ScreenshotHistoryCompactor already change earlier requests and leave the thinking blocks in place. Each new request can therefore fail the check, and we recover through the reactive `dropMismatchedThinking` path. Under `drop_block`, the API drops the first mismatched block **and every later one**, including the current request's own thinking.
- **Decision:** `apiMessages()` removes every thinking and redacted_thinking block before `requestStart` (a leading run). With that in place, stubbing earlier `write_file` and `edit_file` inputs is safe, so CT item 2's input stub is **in**.
  - **Needs orchestrator sign-off.** It is removal, not editing, so CT's rule that thinking blocks are never edited still holds. But the model no longer sees reasoning from earlier requests.
  - The docs call dropping thinking once at a boundary low-impact. The cache already resets at each request boundary because of today's compactors, so this adds no cache cost.

**D2. Server-side context management does not replace CT items 2 and 4. Trim on the client.**
- What the API offers. Source: https://platform.claude.com/docs/en/build-with-claude/context-editing
  - `clear_tool_uses_20250919`, beta `context-management-2025-06-27`.
  - Supported on all three 5.5 models. It never invalidates thinking.
  - Defaults: trigger 100k input tokens, keep 3, `clear_tool_inputs` false.
  - It invalidates the cache each time it clears and inserts placeholder text that we don't control.
- Why it misses item 2: it clears by count and threshold, not at request boundaries. A low trigger would invalidate the cache on many turns.
- Why it misses item 4: it has no "superseded by a later write" rule, and we couldn't test the placeholder offline.
- Compaction (https://platform.claude.com/docs/en/build-with-claude/compaction, betas `compact-2026-01-12` and on-demand `compact-2026-09-04`) is a model-written summary, which CT's non-goals exclude in v1.
- Revisit `clear_tool_uses` as the 80% guard if the client guard turns out to be fragile (see risks).

**D3. Context windows: 1,000,000 tokens for all three models**, with no beta header. Max output is 128k. Source: https://platform.claude.com/docs/en/build-with-claude/context-windows ("These models have a 1M-token context window"). Store it as `ClaudeModel.contextWindow`.

## Steps (edit_file first, then trimming)

**1. Pure edit engine.** New `A/FileEdits.swift`: `FileEdits.apply(_ edits: [FileEdit], to text: String) -> Result<String, FileEditError>`, where `FileEdit` is `{oldText, newText, replaceAll}`.
- Edits apply in order and all or nothing.
- Error cases:
  - empty `old_text`;
  - not found (tell the agent to `read_file` first);
  - matches N times (add surrounding lines or set `replace_all`);
  - no-op (`old_text == new_text`).
- Every error names the edit's 1-based index.
- Failing test first: `FileEditsTests`, one test each for single edit, ordered multiple edits (the second sees the first's output), all-or-nothing, not found, ambiguous, replace_all, no-op and empty old_text.
- Verify: `swift test --filter FileEditsTests`.

**2. Tool definition and validation.**
- In `A/AgentTools.swift`:
  - add the `edit_file` definition: `name` (file name rules) and `edits` as an array whose items are `{old_text, new_text, replace_all?}`, with an `items` schema that mirrors `runStepSchema` (`additionalProperties: false`, `required` listed);
  - add `"edit_file"` to `strictToolNames` (11 → 12);
  - add `case "edit_file"` in the validator (`:392`) → `.editFile(name:, edits:)`. A non-empty `edits` is required.
- Add `"edit_file"` to `projectChangingToolNames` in `A/AgentReply.swift`.
- Failing tests:
  - a validator test for valid input, missing or empty `edits`, and a bad name;
  - an `AgentReply`/changedProject test showing an edit_file call counts.
- The existing strict-count test (`ClaudeRequestTests:113/117`, ≤ `maxStrictTools-2`) must still pass.
- Verify: `swift test --filter 'ClaudeRequestTests|ToolValidator|AgentReply'`.

**3. Executor.**
- In `A/ProjectToolExecutor.swift`, handle `.editFile`:
  - if the file is missing, return the error "<file> doesn't exist; use write_file to create it";
  - otherwise read the text, run `FileEdits.apply`, and write;
  - return the same `.wroteFile(name:bytes:change:)` effect as `write_file`, with `LineDiff.compute(old:new:)`.
- On failure the file stays untouched and the result is `isError: true`.
- Failing test in the executor suite: a successful edit gives the same result and effect shape as write_file; a missing file errors; a failed edit leaves the bytes unchanged.
- Verify: `swift test --filter ProjectToolExecutor`.

**4. Labels.** Add "Editing <file>" while the call streams, plus the log and run-summary labels, wherever write_file appears:
- `A/PartialToolInputScanner.swift`;
- `A/AgentLogPresentation.swift:265/293/330`;
- `A/AgentRunPresentation.swift:29`;
- `AgentRunner.target(of:)` (`:755`).

Failing tests: a scanner test (a partial `{"name":"Foo.swift","edits":[…` yields Editing Foo.swift) and a presentation label test. Verify with the scanner and presentation suites.

**5. Prompt.** In `A/AgentPrompt.swift`:
- add "Use edit_file to change existing files; write_file for new files or near-total rewrites."
- remove "You have a limited number of builds, so check your code carefully" (`:50`).

AgentPrefix freezes the prompt and tools per thread, so only new threads get edit_file; old threads replay their stored prefix unchanged. That is correct. No test needed: this is copy (the TDD exception noted), except that an AgentPrefix test asserts `current.tools` contains edit_file.

**6. Build errors with source.** `A/BuildFeedback.swift`: `format(_:source: ((String) -> String?)? = nil)`.
- For each shown diagnostic (cap stays 30), add:
  - the line before, the failing line and the line after, numbered as in the file;
  - a caret line under the column. Copy leading tabs, and clamp the caret to the line's end;
  - the notes, indented.
- `maxBytes = 8192`. Once the next block would pass it, the remaining diagnostics fall back to one line each.
- The caller at `A/ProjectToolExecutor.swift:316` passes a reader for the project's text files. The `failed_builds` outcome at `AgentRunner.swift:794` keeps one-line output.
- Also make the result's first line "Build failed with N errors:"; step 9 needs the count.
- Failing tests (`BuildFeedbackTests`):
  - context at file start (line 1) and end (last line);
  - caret column, including a line with a non-ASCII prefix;
  - notes;
  - byte-cap fallback (output ≤ 8192 bytes and every diagnostic still named);
  - nil source keeps today's format.
- Verify: `swift test --filter BuildFeedbackTests`.

**7. Cut-off tool calls.**
- In `A/AgentRunner.swift` `runTools(of:)` (`:496`), when `stopReason == .maxTokens`:
  - run every call except the last;
  - give the last one an error result with EF's exact text ("Your output was cut off before this call finished. Make smaller edits (edit_file) and try again."), placed in order inside the single user message;
  - add a `.toolError` log entry;
  - continue the loop. The single-call case is rejected the same way and is not an apiError.
- Failing test with the scripted backend (e.g. in `AgentRunnerReferenceTests` or a new `AgentRunnerCutoffTests`): a max_tokens turn with two `write_file` calls writes the first file, doesn't write the second, and the next request carries both results with the second `isError`.
- Verify: `swift test --filter AgentRunnerCutoff`.

**8. Measure.**
- Add `ClaudeModel.contextWindow` (1_000_000 for each case) in `A/Claude/ClaudeModel.swift`.
- Set `thread.contextTokens = input + cacheRead + cacheWrite` from the last `.turnUsage` on **every** settle path. Today it is set only on pause (`AgentChat.swift:386`); reuse `contextTokens(in:)` (`:757`).
- Failing test: an `AgentChatTests` case where the scripted backend returns usage and, after a completed request, `thread.contextTokens` equals the sum and the header subtitle shows it.
- Verify: `swift test --filter 'AgentChatTests|ClaudeModel'`.

**9. Earlier-request trimmers (pure).**
- New `A/ThinkingHistoryStripper.swift`: `strip(_:before:)` removes `.opaque` blocks of type `thinking`/`redacted_thinking` before `requestStart`. If that would leave an assistant message empty, it becomes a one-text-block placeholder.
- New `A/FileHistoryCompactor.swift`: `compact(_:before:)`, idempotent, following the `WebHistoryCompactor` pattern:
  - `read_file` results → `[read <file>, N lines — call read_file for the current contents]`;
  - build results, success **or** error → their first line;
  - `write_file` inputs → `contents: "[wrote <file>, N lines]"`;
  - `edit_file` inputs → each edit's texts replaced with stubs, keeping the input's shape valid.
- Wire both into `apiMessages()` (`:484`): strip, then the existing compactors, then FileHistoryCompactor, then expansion.
- Failing tests (`FileHistoryCompactorTests`, `ThinkingHistoryStripperTests`):
  - earlier requests are stubbed and the current request is untouched;
  - compacting twice gives the same result;
  - thinking blocks at or after `requestStart` stay byte-equal;
  - error results other than build results are untouched.
- Prefix test (`AgentRunnerPrefixStabilityTests`):
  - a recording backend drives a three-turn request in a thread that has an earlier request;
  - turn k's encoded `messages` (via `ClaudeRequest`, with `cache_control` keys removed because the marker legitimately moves) must be a byte prefix of turn k+1's;
  - no thinking block may appear before `requestStart`.
- Verify: `swift test --filter 'HistoryCompactor|ThinkingHistoryStripper|PrefixStability'`.

**10. 80% / 95% guard.**
- Pure `A/ContextGuardTrimmer.swift`: `trim(_:through:)`.
  - Up to the boundary, stub `write_file`/`edit_file` bodies that a later write, edit or delete of the same file supersedes, and `read_file` results older than the latest write to that file.
  - Strip **all** thinking blocks before the boundary, as D1 requires.
- In the runner:
  - after `account(for:)`, compute `measured + output`. Output is counted because the next request carries it.
  - If that is ≥ 80% of `contextWindow` and the guard hasn't fired, set `guardBoundary = messages.count`. `apiMessages()` then applies the trim at that boundary on every later turn of this request: one batch, so one cache rewrite.
  - If the next measurement is still ≥ 95%, end with a new `Outcome.contextFull`, text: "This chat is too long to continue. Start a new chat to keep working on this project."
  - Also map an API "prompt is too long" 400 to `.contextFull`.
  - The card offers New Chat (presentation flag, plus the app card reusing the existing New Chat action).
  - Persisted `thread.messages` stay complete.
- Failing tests:
  - trimmer supersede rules;
  - runner with injected usage: 79% means no trim; 81% trims the next turn once and never again;
  - after the trim, still ≥ 95% ends in `.contextFull`;
  - a jump from 50% to 96% trims, then checks;
  - the stored thread is unchanged;
  - presentation shows New Chat for `.contextFull`.
- Verify: `swift test --filter 'ContextGuard|AgentRunnerContext|AgentChatPresentation'`.

**11. Sim e2e.**
- Extend the stub-model script used by `scripts/sim-agent-e2e.sh` with one `edit_file` turn on an existing file, and assert the file changed.
- Verify: `scripts/sim-agent-e2e.sh`, with xcodebuild under `heavy`, in the background. Shut down only your own simulator UDIDs.

**12. Gate.** Run the full suite (`heavy swift test`, background) and the host Debug build. Then a fresh-context review of the whole diff at a stated bar.

## Risks
- **Pause and resume lose guard state.** A paused request (AgentPause) that resumes in a new runner would forget `guardBoundary`, so the prefix changes and the reactive `drop_block` path kicks in. Persist `guardBoundary` in `pendingRequest`, or accept and log this.
- **Strict schema for nested optional `replace_all`.** Mirror an existing nested strict schema exactly. The request-encoding test should check the edit_file schema has `additionalProperties: false` at both levels.
- **Caret columns.** swiftc columns may be UTF-8 byte offsets. The test pins "caret never past the line end" rather than an exact cell for non-ASCII lines.
- **Losing earlier-request reasoning** (D1) may change the agent's behavior on multi-request chats. The eval baseline spec (`2026-12-08-agent-eval-baseline`) should measure it.
- **The 80% guard almost never fires on 1M windows.** Haiku 5.5 prices prompts over 100k higher, so the existing `newChatSuggestedAboveTokens = 150_000` hint matters more for cost than the guard does.
- **The client guard stays fragile.** If it does, D2's fallback is server-side `clear_tool_uses` with `clear_tool_inputs: true` and `clear_at_least`, which is thinking-safe.

## Open questions (the specs didn't settle these)
1. **Approve D1:** remove earlier-request thinking blocks. This also fixes the drop-cascade the existing compactors cause. If rejected, CT's input stubs and the guard's body trims can't ship safely; only tool results get trimmed, and the existing drop path stays.
2. **Guard measure:** count output tokens toward the 80%/95% thresholds (the plan does) or use CT's input + cache measure only?
3. **Build result first line:** OK to change it to "Build failed with N errors:" so the stub carries the count?
4. **Hitting the API's prompt-too-long 400 directly:** treat it as `.contextFull` (the plan does) or as a generic API error?

## Resolved (orchestrator)
1. **D1 approved.** `apiMessages()` removes every thinking and redacted_thinking block before `requestStart`. Removing them is consistent with the spec's rule that thinking blocks are never edited. This also fixes the drop cascade the existing compactors cause; note that in the merge commit. The eval baseline will measure the behavior change.
2. **Guard measure:** count output tokens toward the 80% and 95% thresholds.
3. **Build result first line:** yes, "Build failed with N errors:".
4. **Prompt-too-long 400:** maps to `.contextFull`.
5. **Pause/resume guard state:** accepted, not persisted. With 1M windows the guard rarely fires, and a resume falls back to the existing drop path. Log it when it happens.
6. **D2 (client-side trimming) and D3 (1M windows):** accepted as written, with the sources cited above.
