# Plan: agent clarifying questions (`ask_user`)

Spec (source of truth): `docs/specs/2026-12-04-agent-questions.md`. Save this plan as `docs/plans/2026-12-04-agent-questions.md`.
Paths: `ERK = host/EditRunKit/Sources/EditRunKit/Agent`, tests in `host/EditRunKit/Tests/EditRunKitTests/Agent`. The UI files are in `host/Sources/UI/` (`AgentChatSheet.swift`, `AgentChatHistory.swift`), not in `host/Sources/Agent/`.

## Findings that shape the design
1. **The codec rejects a checkpointed ask today.** `AgentThreadCodec.validateStructure` (:117) throws "tool calls without results" when the last message has a `tool_use` with no answer. A thread checkpointed while asking would load as damaged, so the codec has to accept an unanswered tail.
2. **Results gathered before the ask are not persisted.** `runTools` keeps earlier results in memory (`pendingResults`, :268) until the round ends. If `ask_user` shares a turn with `write_file`, a kill would lose the write's `tool_result` while its effect stays on disk. **Decision (not in the spec):** `ask_user` is honoured only when it is the only `tool_use` in its turn. If mixed, the other calls run as usual and `ask_user` gets the error result "ask_user must be the only tool call in its turn; the other calls ran. Ask again on its own." The pending state is then always exactly one trailing assistant message holding one `ask_user`.
3. **Counters exist only in the runner.** The runner's counters and `LoopState` (`lastBuildSucceeded`, `dirty`) live only in memory, and `AgentRequestSummary` is written only at `finishRequest`. Resume needs a persisted in-progress record.
4. **The tool table only handles string parameters.** `AgentTools.definitions` and `ToolValidator` assume flat string parameters. `ask_user` needs a nested schema, so it gets its own spec and validator, appended to the table rather than inserted into it.

## Overlap with the home-screen feature (`set_app_icon`)
- **`AgentTools.swift`:** I touch only two lines: `specs = definitions.map(…) + [AskUser.spec]` and one early branch in `validate` (`if name == AskUser.name { return AskUser.validate(input) }`). The unknown-tool message lists `AgentTools.toolNames`, which includes `ask_user`. The `ToolCall` enum gains `.askUser(AgentQuestionBatch)`.
- **Exhaustive switches:** both features add a `ToolCall` case, so both must edit `ProjectToolExecutor.run` and `AgentRunner.target(of:)`. Expect a trivial merge conflict in each. Land questions first or rebase; the conflict is mechanical.
- **`AgentPrompt.swift`:** the questions section goes at the very end of the string, after "Workflow:". The icon feature will most likely add a line under "Tools:". If the line naming `ask_user` under "Tools:" conflicts, keep both lines.

## Chunk A: model, tool, validation (EditRunKit, pure)
**Step A1: new file `ERK/AgentQuestions.swift`**
- Types:
  - `AgentQuestion {id, question, options:[String], allowText:Bool}`
  - `AgentQuestionBatch {toolUseID, questions}` (Equatable, Sendable)
  - `AgentAnswer {questionID, choice:String?, text:String?, youDecide:Bool}`
  - `enum AskUser { name, spec, validate(input) -> Result<[AgentQuestion], ToolInputError>, result(for:answers:) -> String, parseResult(_:) -> [(question, answer)]? }`
- Validation rules:
  - 1–4 questions, and each `id` is non-empty and unique.
  - `question` is non-empty after trimming.
  - 0–5 options, each non-empty.
  - `allow_text` must be a bool, and no extra keys are accepted.
  - A question with no options has `allowText` forced to true; it is not an error.
- The result is `JSONValue.serialized()`, for example `{"answers":[{"id":"q1","question":"…","choice":"Dark"},{"id":"q2","question":"…","text":"…"},{"id":"q3","question":"…","skipped":"user said \"you decide\""}]}`. History parses it back, so it must round-trip.
- Failing tests (`AgentQuestionsTests.swift`):
  - 0 or 5 questions → error
  - 6 options → error
  - empty question → error
  - duplicate ids → error
  - bad type → error
  - valid input decodes in order
  - "You decide" is encoded as `skipped: user said "you decide"`
  - the result round-trips through `parseResult`

**Step A2: wire the tool into `AgentTools`, `ToolCall` and `ProjectToolExecutor`**
- Additive edits as described above.
- `ProjectToolExecutor.run(.askUser)` returns an error outcome ("handled by the runner"). It is never reached in normal use.
- Failing tests (`ToolValidatorTests`): `ask_user` is in `AgentTools.specs` with an array schema and `additionalProperties: false`; validating `ask_user` gives `.askUser`; the unknown-tool message lists `ask_user`.

**Verify:** `cd host/EditRunKit && swift test --filter 'AgentQuestionsTests|ToolValidatorTests'`

## Chunk B: runner suspend, caps, cancel (review with `review.concurrency`)
**Step B1: handler injection and the asking phase**
- `public typealias AgentQuestionHandler = @MainActor (AgentQuestionBatch) async throws -> [AgentAnswer]`.
- `AgentRunner.init` gains `askUser: AgentQuestionHandler? = nil`.
  - nil (one-shot Stage 4 runs and `EvalRunner`) → the result is the error "The user isn't available; decide yourself and mention your choices in the summary." Those runs can never hang.
- `Phase` gains `.asking(AgentQuestionBatch)`.
- `AgentLogEntry.Kind` gains `.askedQuestions(count: Int)`.
- In `runTools`, before `perform`, a `.askUser` call does the following:
  1. If it is not the only call, or `askRounds >= maxAskRounds (3)`, it gets an error result. The fourth-round text: "You've asked 3 rounds of questions in this request. Decide the rest yourself and say what you chose in your summary."
  2. Otherwise: `askRounds += 1`, append the log row, set `phase = .asking(batch)`, call `onCheckpoint(messages)` (thread ends with the assistant `tool_use`), stamp `askStartedAt`, `try await handler(batch)`, and add the time waited to `askingSeconds`.
  3. Validate the answers: every id answered once; a choice must be one of the options; text must be non-empty. Invalid answers are a programmer error → `.apiError("invalid answers")`.
  4. Record `{asked: n, answered: n − youDecide}` in `questionRounds`, append the `tool_result`, and continue.
  5. If the handler throws `CancellationError`, return `.cancelled`. `closeThread` then writes "Not run" as it does today.
- Waiting for the user never consumes a turn: a turn is counted only per model call. `wallTimeSeconds` excludes `askingSeconds`.
- `Caps` gains `maxAskRounds = 3`.
- Failing tests (`AgentRunnerQuestionsTests.swift`, ScriptedBackend):
  - `ask_user` suspends: phase is `.asking`, the checkpoint's last message is the assistant `tool_use`, and the backend has had exactly 1 request.
  - After answering, request 2's last user message holds the matching `tool_result` with the encoded answers.
  - The 4th ask in one request gets the decide-yourself error and the handler is not called.
  - Ask mixed with `write_file`: the file is written, the ask gets an error, and the handler is not called.
  - `cancel()` while asking → `.cancelled`; the thread ends with a user "Not run" result for the ask and passes `AgentThreadCodec` round-trip validation.
  - A nil handler gives the error result.
  - Waiting does not add turns, and `wallTimeSeconds` excludes it (fake clock advanced inside the handler).

**Step B2: resumable progress**
- `public struct AgentRunner.Progress: Codable, Equatable`: `turns`, `builds`, `failedBuilds`, `askRounds`, `questionRounds`, `usage`, `knownCostUSD`, `hasUnpricedTurn`, `servedModels`, `log`, `lastBuildSucceeded`, `dirty`, `wallTimeSeconds`.
- Exposed as `runner.progress`.
- `start(resuming messages:, progress:, prompt:)` requires messages ending in a user message. It seeds every counter and `LoopState` from `progress`, and wall time continues from `progress.wallTimeSeconds`.
- Failing test: a runner resumed with `turns = 39` and `maxTurns = 40` gets exactly one more turn. A resumed run with `lastBuildSucceeded && !dirty` that ends its turn → `.succeeded`. `makeRecord` carries the restored counters.

**Verify:** `swift test --filter 'AgentRunner'` (covers the old and new runner suites).

## Chunk C: persistence and resume-on-load (`AgentThread`, codec, `AgentChat`; `review.concurrency`)
**Step C1: codec and the pending record**
- `AgentThread` gains `pendingRequest: AgentPendingRequest?`, where `AgentPendingRequest: Codable` = `{index, prompt, firstMessageIndex, startedAt, progress}`.
- The codec writes the `pendingRequest` key only when it is non-nil and reads it when present. Schema stays 1 (additive optional key).
- `validateStructure` accepts unanswered `tool_use`s **only in the final message, and only if it is an assistant message**. Every earlier message keeps today's checks.
- Failing tests (`AgentThreadCodecTests`):
  - A thread with a dangling assistant tail decodes.
  - A dangling `tool_use` in the middle still throws.
  - `pendingRequest` round-trips.
  - An old file without the key decodes to nil.
  - **The old `AgentLogEntry` schema still decodes:** a golden fixture of today's `thread.json` (all six `Kind` cases) decodes to the same values.

**Step C2: pure tail resolution, `AgentThread.resolvingTail() -> (AgentThread, AgentQuestionBatch?)`**
- No dangling tail → unchanged, nil.
- The trailing assistant message's only `tool_use` is `ask_user`, the input validates, `pendingRequest != nil`, and `firstMessageIndex < messages.count` → unchanged, plus the batch. This is the resumable case.
- Anything else dangling, or a stale `pendingRequest` with no ask tail, gets this treatment:
  - Append one user message answering every dangling id with `AgentRunner.notRun` (`isError` true).
  - If `pendingRequest` was set, convert it to an `AgentRequestSummary` (outcome `cancelled`, log, usage and cost from its progress) appended to `requests`, then clear it.
- Failing tests:
  - A trailing ask with a pending record is detected and the batch is returned.
  - A trailing `write_file` + `build` gets two "Not run" results and the result passes validation.
  - A trailing ask without a pending record is closed.
  - A trailing ask whose input is invalid is closed.
  - A pending record without a tail becomes a summary.

**Step C3: `AgentChat` pending state and the answer path**
- `AgentChat` gains:
  - `pendingAsk: AgentQuestionBatch?` (observed)
  - `isAwaitingAnswer`
  - `answer(_ answers: [AgentAnswer]) async throws -> AgentRequestSummary?`
  - error case `AgentChatError.awaitingAnswer`
- **Checkpoint:** when the runner's phase is `.asking`, `checkpoint` also stores `pendingRequest` built from `runner.progress` plus the request's index, prompt, `firstMessageIndex` and `startedAt`. Every other checkpoint clears it. `send` passes the runner a handler that sets `pendingAsk` and suspends on a `CheckedContinuation` wrapped in `withTaskCancellationHandler`; cancelling resumes it with `CancellationError`.
- **In-process answer** (a runner is asking): resume the continuation, clear `pendingAsk`, return nil. `send` returns the summary as usual.
- **Load:** `load()` decodes the thread, calls `resolvingTail()`, persists the result if it changed, and sets `pendingAsk` in the resumable case.
- **Resumed answer** (no live runner):
  1. Append the user `tool_result` from `AskUser.result`.
  2. Clear `pendingRequest` and persist.
  3. Make a fresh runner (thread model, same handler) and call `start(resuming:progress:prompt:)`.
  4. `finishRequest` uses `pendingRequest.index`, `firstMessageIndex` and `startedAt`, so it is the same request index. Wall time = saved + new segment, excluding further asks.
- **`cancel()` with no live runner:** `cancel()` with no live runner but a pending ask closes the tail as "Not run" and appends a `cancelled` summary.
- **Blocked while pending:** `send` throws `.awaitingAnswer`, `canUndo` is false, and `newChat` clears everything.
- Failing tests (`AgentChatQuestionsTests.swift`):
  - In-process: ask → answer → build → one summary with index 0 and `questions == [{2, 1}]`.
  - **Reload:** run until asking; drop the chat object without answering, keeping the file; make a new `AgentChat` and load → `pendingAsk` is set and the request count is still 0. Answer → the backend's next request starts from the saved messages plus the `tool_result`; the summary has index 0, the turn total continues from before the reload, and `firstMessageIndex` is unchanged.
  - A reload with a non-ask dangling tail is closed and saved.
  - `send` while pending throws.
  - `cancel` while pending leaves a valid thread plus a `cancelled` summary.

**Verify:** `swift test --filter 'AgentChat|AgentThreadCodec'`

## Chunk D: presentation and records (EditRunKit, pure)
**Step D1: log row and records**
- `AgentLogPresentation` maps `.askedQuestions(n)` to the row "Asked N questions" (symbol `questionmark.bubble`, accent tone). The digest is unchanged.
- `AgentRunRecord` and `AgentRequestSummary` gain `questions: [QuestionRound]?` (`{asked, answered}`), optional so old files decode.
- Tests: row text, singular "Asked 1 question", an old `agent.json` decodes with `questions == nil`, `makeRecord` includes the rounds.

**Step D2: answer draft and history**
- `AgentAnswerDraft` (struct, pure) holds the card state: `select(option:)`, `setText`, `youDecide`, `canContinue` (every card has a choice, non-empty text or "You decide"), and `answers`. Typing text keeps any chosen chip; both are encoded.
- `AgentQuestionHistory.pairs(in: AgentThread, request:)` returns `[(question, answer)]` for each ask round inside the request's message range, parsed from the `tool_use` input plus the `tool_result` text. A "Not run" or error result shows as "Not answered".
- Tests: `canContinue` is false until every card has an answer and true once all do; pairs extracted for 2 rounds; a cancelled ask shows "Not answered".

**Verify:** `swift test --filter 'AgentLogPresentation|AgentRunRecord|AgentChatPresentation|AgentQuestion'`

## Chunk E: host UI and session (UI styling is a TDD exception; verified in the sim)
**Step E1: `AgentChatSession`**
- Mirrors `pendingAsk` and adds `answer(_:)`, which on a resumed ask runs like `perform()`, including the build launch and `AgentRunRecorder` record.
- `isEditorLocked = isRunning || pendingAsk != nil`.
- Idle timer: on `.asking`, call `setIdleTimerDisabled(false)`; on resume, set it back to true. This is observed via the existing `observeLog` or phase hook.
- `writeProgress` writes the phase "asking".
- `load()` surfaces a resumable ask.

**Step E2: new `host/Sources/UI/AgentQuestionCards.swift`**
- Each card shows the question, option chips (selection state), a text field when `allowText`, and a "You decide" chip.
- `AgentChatSheet`: while `pendingAsk` is set, the bottom bar is replaced by **Continue** (disabled until `draft.canContinue`) and **Cancel**.
- `AgentChatHistory`: the answered rounds collapse to question → answer rows.
- New with Agent is unchanged.
- Run `xcodegen generate` in `host/` for the new file.

**Step E3: `-ui-demo agent-ask` scene and screenshots**
- A static scene with 2 cards, one answered and one "You decide".
- `scripts/sim-agent-ask-screens.sh` follows the pattern of `sim-stage6-screens.sh` and writes `work/dist/screens/agent-ask-{light,dark}.png`.

**Verify:** `cd host && xcodegen generate`, then build and install the Debug app through the existing build step under `heavy`, run in the background.

## Chunk F: simulator end-to-end (`-agent-chat-e2e`)
**Step F1: extend the scenario and `AgentChatE2EVerdict` (verdict extension written test-first in `AgentChatE2EVerdictTests`)**
1. Request 0 (in-process): the script returns `ask_user` with 2 questions. The scenario waits for `session.pendingAsk`, answers (one choice, one "You decide"), then write → build → success.
2. Request 1 asks again. The scenario writes `Documents/agent-chat-e2e/ASKING` and parks.
3. The shell script sees `ASKING`, runs `simctl terminate`, then relaunches with `-agent-chat-e2e -agent-chat-e2e-resume`.
4. Phase 2 uses a fresh ScriptedBackend holding the remaining steps. It loads, finds `pendingAsk`, answers, builds, and then does the existing Undo checks.
- The verdict adds:
  - Both asks produced `tool_result`s with the encoded answers.
  - Request 1's summary has index 1, only one summary per request, turn counts that continue across the kill, and `questions` present.
  - Phase 2's first backend request equals the saved thread plus the answer.
- The existing Undo checks stay.

**Verify:** `heavy scripts/sim-agent-chat-e2e.sh` (background) → `AGENT CHAT E2E PASS`. Post the two screenshots and the e2e JSON to Evan with `leo_chat_post`.

## Chunk G: live Haiku smoke (one run; ask Evan before any re-run)
- **Harness:** add `-agent-answers you-decide` to the `-agent-live` one-shot path (`host/Sources/AgentE2E.swift`). It passes a handler that answers "You decide" to every question and records each batch.
- **Output:** `agent-live.json` gains `asks: [{round, count, beforeFirstWrite: Bool}]`.
- **Verdict:** `scripts/agent-live-verdict.py` keeps its pass criteria and prints `asked_before_write=yes/no` plus the cost. Asking is reported, not gated: one Haiku sample is a signal, not a pass/fail.
- **Command** (key only through an `op run` env reference, never printed; the script's leak check stays):
  `AGENT_API_KEY="$ANTHROPIC_API_KEY" scripts/sim-agent-live.sh "make me a habit tracker" claude-haiku-5-5 -agent-answers you-decide`
  This needs `sim-agent-live.sh` to forward the `-agent-answers` flag (one case line).
- **Budget:** a Haiku request at Stage 5 cost cents; the hard ceiling is $5 total. Run once, and get approval before any retry.
- **Done:** a docs/history/RESULTS.md section with the ask rate (1/1 or 0/1), cost, e2e result, screenshots, and Evan's device verdict (filled in later).

## Review gates (bar: fix P0/P1 and anything a real user can hit; record the rest as accepted risks)
- A+D → `review`
- B+C → `review.concurrency` (continuation and cancellation, persistence integrity)
- E+F+G → `review`
- One re-review only when a round finds a P0/P1, and it checks only the fix delta.
- Full EditRunKit `swift test` plus the sim e2e run once at the merge gate, under `heavy`.

## Dispatch sizing
- A, D: `implement`, medium effort.
- B, C: `implement`, high effort, sequential (C depends on B's `Progress`).
- E, F, G: `implement`, medium effort, after C. E3's visual cards are UI work; per the rule that mockups go to `implement.design`, send the card styling there if Evan wants a design pass.

## Risks and open questions
1. **Mixed `ask_user` turns are rejected** (Finding 2). This is a plan decision, not in the spec. It costs one extra turn when Haiku mixes calls. The alternative is persisting partial results, which needs a new thread field and more resume cases.
2. **Wall time:** "the turn cap is not consumed by wall time" is read as "waiting adds no turns and is excluded from `wallTimeSeconds`". There is no wall-clock cap today. Confirm with Evan if he meant something else.
3. **Downgrade:** an older app build reading a thread saved mid-ask reports it as damaged (it has the old validator). Accepted; dev builds only.
4. **Prompt cache expiry:** a pause longer than the cache TTL means the first resumed turn writes the cache again (higher cost on that turn). Expected; noted for docs/history/RESULTS.md.
5. **Thinking signatures:** resume re-sends messages byte-for-byte through the codec (opaque blocks are kept in order), so signatures stay valid. The reload test should include an opaque thinking block.
6. **Chip and text together:** both are allowed and both are encoded. The spec says "option chips + optional text field"; an alternative is that text replaces the chip.
7. **Sheet dismissed while asking:** the continuation stays pending in `AgentChat`, and reopening the sheet shows the cards. A kill falls back to resume-on-load. Dismissing must not cancel.
8. **Haiku may not ask** on "habit tracker" even with the prompt section. One sample can't establish a rate; the device test with Evan is the real check.
9. **`set_app_icon` merge:** expect a mechanical conflict in the `ToolCall` switches; both features also add `Phase` and log-kind cases only if icon does too.

## Orchestrator resolutions (2026-12-04)
1. Risk 1 accepted: `ask_user` must be the only tool call in its turn (mixed → error result).
2. Risk 2: interpretation confirmed — waiting adds no turns and is excluded from wallTimeSeconds; no wall-clock cap is added.
3. Risk 6: chip + text both allowed and both encoded.
4. Risk 7: dismissing the sheet never cancels a pending ask.
5. Implementation runs in its own worktree/branch `agent-questions`; it merges to main before `home-screen` (which rebases and resolves the ToolCall switch conflicts).
6. Card styling stays with `implement` (TDD exception, screenshots reviewed by the orchestrator); no separate design pass unless Evan asks.

## Deviations (implementation of Chunks A–D, branch `agent-questions`)
1. **`ToolCall.askUser` carries `[AgentQuestion]`, not `AgentQuestionBatch`.** `ToolValidator.validate(name:input:)` has no tool-use id; the runner builds the batch from the call's id.
2. **`options` and `allow_text` are optional in the `ask_user` schema and validator** (default `[]` and `false`, forced `true` when there are no options). Only `id` and `question` are required, so a model that omits them doesn't burn a turn on an error result.
3. **System prompt section (spec Design 3) had no plan step.** Added as its own commit after B1: one line under "Tools:" and a "Questions:" section at the end of the string, with `AgentPromptTests`.
4. **Two extra `AgentChatError` cases:** `noPendingQuestion` and `invalidAnswers(String)`. `answer` validates with `AskUser.problem(in:for:)` before resuming, so a bad UI answer leaves the question pending instead of ending the run.
5. **Shared helpers:** `AgentRequestSummary.changedFiles(in:)` moved out of `AgentChat` (private) so tail resolution can reuse it, and `AgentThread.closingOpenCalls()` is public (used by `resolvingTail` and by `AgentChat.cancel()` for a reloaded ask).
6. **Resumed answers record their question round in `AgentChat.answer`.** The runner records a round only after its handler returns, so a request resumed in a new runner would otherwise lose the round it was paused on. Found by the reload test.
7. **`QuestionRound`** is a top-level type. `questions` on `AgentRunRecord` and `AgentRequestSummary` is nil when the request asked nothing, so existing records don't change.
8. **History API:** `AgentQuestionHistory.rounds(in:request:)` returns `[[AgentQuestionExchange]]` (one list per ask round) instead of a flat `pairs`, so the UI can collapse per round. An ask still waiting for its result is not listed.
9. **D1's log row and run-status label landed in B1.** The new `Kind` and `Phase` cases broke existing exhaustive switches; the presentation test was written first against a placeholder row.
10. **The runner sets `phase = .tool("ask_user")` once an ask ends, on every path.** Without it, the final checkpoint of a cancelled run still read as `.asking` and re-wrote a pending record.
11. **E: `AgentChatSession` cancels on teardown.** `deinit { sendTask?.cancel() }`, and `discard` calls `cancel()`, so a suspended ask is never leaked. `isEditorLocked` is `isRunning || pendingAsk != nil`, which also covers an ask reloaded after a relaunch. The runs' Tasks capture `[weak self]` so the deinit can run.
12. **E: reloaded ask resumes in a new runner.** `AgentChatSession.answer` has two cases: a live request resumes the continuation; after a relaunch it sets `isRunning` and starts `perform(skippingLog:)` on the same request index.
13. **E: `-ui-demo agent-ask`** is a new scene (seeded paused request, answers preset through `AgentChatDemo.exampleDraft()`), with `scripts/sim-agent-ask-screens.sh`. Screenshots are verified by eye; UI styling is a TDD exception.
14. **F: two-phase e2e.** `-agent-chat-e2e` now parks on `ASKING` mid-ask; `scripts/sim-agent-chat-e2e.sh` runs `simctl terminate`, then relaunches with `-agent-chat-e2e-resume`. Phase 1 hands phase 2 `phase1.json` plus thread copies in `Documents/agent-chat-e2e/`. The verdict gained `QuestionObservation` (answers reached the tool results, one summary per request, turn counts unbroken across the kill, the resumed run starts from the saved thread plus the answer).
15. **G: harness hook.** The one-shot `-agent-live` path runs through the registry's chat session, so `AgentKit` gained an optional `chatCreated` callback (nil in the app) and the scenario answers "You decide" from it. `asks` are `{round, count, beforeFirstWrite}`; `beforeFirstWrite` reads the pending checkpoint's log for a file write or delete. Asking is reported by `agent-live-verdict.py` (`asked_before_write`, cost), never gated.
16. **Environment: private simulator.** Verification ran on its own simulator and `derivedDataPath` (`work/build/dd`), not the shared one, to avoid clobbering the `home-screen` worktree.

## Accepted risks (from the A–D reviews)
1. A kill between `answer`'s save and the next checkpoint loses that request's summary, the same as any kill mid-request today.
2. A question id made only of whitespace is accepted (it only has to be non-empty and unique).
3. Text in an answer to a question with `allowText == false`, from a direct API caller, is accepted. The answer UI never offers it.
4. A double-tap on Continue after a relaunch relies on main-actor FIFO ordering of the two `answer` calls; there is no other guard.
5. A request resumed after a kill gets a second run folder, so one request can have two run records.
6. Cancelling a reloaded ask writes no `agent.json`; only the thread records the cancelled request.
7. Observation registrations accumulate over a session's life (each `withObservationTracking` re-registration); they end when the session is released.
