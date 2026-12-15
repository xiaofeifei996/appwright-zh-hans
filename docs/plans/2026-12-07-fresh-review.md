# Plan: Fresh-context code review (spec `docs/specs/2026-12-07-fresh-review.md`)

Main is at 8777e64. All tests run in `host/EditRunKit` (Swift Testing, `Tests/EditRunKitTests/Agent/`). Three explore dispatches checked the code for this plan; file:line refs below come from them.

## Decisions

1. **Getting the start and end file state.** Today only the start of a request is saved: snapshot `n` is taken in `AgentChat.send` (`AgentChat.swift:248`). `AgentRequestSummary` doesn't record which snapshot is its own, and the end state isn't saved anywhere. Using snapshot `n+1` as the end is wrong whenever the user edited files between requests. So:
   - Add `snapshotID: Int?` to `AgentRequestSummary`, `AgentOpenRequest`, `ActiveRequest` and `AgentFailedRequest`. Retry and continue keep the original id.
   - In `finishRequest`, when the request changed the project, save the end sources into `agent/snapshots/<n>/.end/` (`order.json` plus the source files, no assets).
   - Undo deletes the whole folder, and so does pruning, so the end goes with the start. That gives us the spec's "snapshot gone → hide" for free. Requests saved before this change have no id, so their button stays hidden.
2. **Diff.** Nothing in the repo makes a unified diff (`LineDiff` only counts changed lines). New pure `UnifiedDiff.make(name:before:after:context: 3)` built on stdlib `[String].difference(from:)`, grouped into `@@` hunks. Added and removed files are diffed against an empty file. Assets, packages, icon and name changes are listed by name only, taken from `filesChanged` and the summary records.
3. **Runner: a small dedicated loop, not `AgentRunner`.** `AgentRunner` is built around edit/build/run. Its `finishOrNudge` turns a text-only end into `.endedWithoutBuild` (`AgentRunner.swift:696-718`). New `AgentReviewer` (~120 lines) runs over `AgentBackend.turn`. In production it gets `RetryingBackend(ClaudeBackend)` with the chat's model and key. It reuses `ClaudeRequest`, `Pricing` and `TokenUsage`.
4. **Read-only tools.** `ReviewToolExecutor` reads the request's end sources, not the live project, so reviewing an older request sees that request's code. It offers:
   - `list_files`, `read_file` and `grep_files`, using the existing `AgentTools` specs and the pure `GrepFiles.search` (`GrepFiles.swift:62`).
   - The live `ProjectToolExecutor` is not used.
   - Any other tool name gets an error `tool_result` ("not available in review").
   - This departs from the spec wording "same executors". See open question 1.
5. **Findings come back through a tool call.** `tool_choice` is hardcoded to `auto` (`ClaudeRequest.swift:30`), so the model can't be forced to call a tool. The final step is a required call to `report_findings`, with this schema:
   - `findings: [{severity: enum high|medium|low, file, line: int (0 = unknown), problem, fix}]`, at most 8.
   - An empty array means "No problems found".
   - Add `report_findings` to `AgentTools.strictToolNames`. With `grep_files` that makes 2 strict tools, well under the 20 cap.
   - Parsing is the reviewer's own `ReviewFindings.parse`, not `ToolValidator`.
   - If the model ends a turn with only text, nudge it once. On turn 5 without a report, add "call report_findings now". Turn 6 without a report is an error the user can Retry.
6. **Persistence.** Add `review: AgentReview?` to `AgentRequestSummary` (optional, so synthesized decoding stays compatible and the schema doesn't change). Running and error states live in memory only. A failed or cancelled review keeps the previous review.
   ```
   AgentReview { findings: [ReviewFinding], usage: TokenUsage, costUSD: Double?, model: String, reviewedAt: Date }
   ```
7. **Cost.** Shown on the Review section with `Pricing.format`. **There is no chat total in the code today.** I add a computed `AgentThread.totalCostUSD` covering requests and reviews, but no new UI. See open question 2.
8. **Lock.** Add `AgentChat.isReviewing` and `isBusy = isRunning || isReviewing`. Every `guard !isRunning` becomes `!isBusy`: send, continue, answer, retry, resume, undo, restore, newChat, open (the 12 call sites listed by the grep). `review()` itself checks `!isBusy`, no `pendingAsk`/`pendingPause`, and `interrupted == nil`. `AgentChatSession` owns `reviewTask`, `cancelReview()` handles Cancel, and `isEditorLocked` includes reviewing.

## Steps (each starts from a failing test)

**1. Snapshot end capture and link.** Files: `AgentSnapshotStore.swift`, `AgentThread.swift`, `AgentChat.swift`, `AgentFailedRequest.swift`.
- Add `recordEnd(id:)`, `sources(id:) throws -> (order, [String:String])?` and `endSources(id:)` (public, built on `prepare`).
- `send`, `retryFailed` and `continueInterrupted` pass the snapshot id through. `finishRequest` sets `snapshotID` and calls `recordEnd` when the project changed.
- Tests (`AgentReviewSnapshotTests`):
  - a finished request that writes a file has `snapshotID` set, and `sources`/`endSources` return the before and after text;
  - Undo removes both;
  - pruning removes both;
  - restore and `diffCount` ignore `.end`;
  - an answer-only request records no end.
- Verify: `swift test --filter 'AgentReviewSnapshot|AgentSnapshotStore|AgentChatRetry'`

**2. `UnifiedDiff` and the review input.** New `Agent/Review/UnifiedDiff.swift`, `AgentReviewInput.swift`.
- `AgentReviewInput.make(intent:before:after:otherChanges:caps:)` returns the user message text: the intent, the diffs, the full end text of changed `.swift` files, and a note for omitted files. Caps are named constants: per-file 20 KB, total 80 KB.
- Tests:
  - a modified line gives the right `-`/`+` hunk with context;
  - an added or deleted file;
  - an unchanged file is absent;
  - over the cap, the file is listed as omitted;
  - no hunk is lost at file boundaries.
- Verify: `swift test --filter 'UnifiedDiff|AgentReviewInput'`

**3. `ReviewToolExecutor` and `ReviewFindings`.** New files under `Agent/Review/`, plus `AgentTools.swift` (the `report_findings` spec and the strict set).
- Tests:
  - `list_files`, `read_file` and `grep_files` answer from the given sources;
  - `write_file`, `build` and an unknown tool each return an error result and change nothing;
  - parsing a valid payload; parsing an empty array (clean); rejecting a bad severity or a missing field;
  - findings capped at 8;
  - `ClaudeRequestTests`: the reviewer's tool list encodes `report_findings` as strict, and the agent's strict count stays ≤ 20.
- Verify: `swift test --filter 'ReviewToolExecutor|ReviewFindings|ClaudeRequest'`

**4. `AgentReviewer` loop.** New `Agent/Review/AgentReviewer.swift`: `run(input:sources:model:) async throws -> AgentReview`.
- Tests, with `ScriptedBackend`:
  - the first request has a single user message, the reviewer system prompt, and only the four reviewer tools;
  - a `read_file` call followed by `report_findings` returns findings, with usage and cost summed over both turns;
  - text-only end → nudge → report;
  - 6 turns without a report → `.reviewIncomplete`;
  - cancellation (`.hang`) → `CancellationError`;
  - an unpriced model → `costUSD` nil.
- Verify: `swift test --filter AgentReviewer`

**5. `AgentChat.review(requestIndex:)` and the lock.** Files: `AgentChat.swift`, plus a new `AgentChat+Review.swift` to keep `AgentChat` under 800 lines.
- Flow: load the sources, build the input, run the reviewer, reload the thread, set `requests[i].review` (matched on `index` and `firstMessageIndex`), save.
- Tests (`AgentChatReviewTests`, built on the `AgentRepliesTests` Rig):
  - **(a)** the review request contains the diff and the intent, and contains no earlier request's prompt or reply text;
  - **(b)** the review survives a reopen of the chat (new `AgentChat` on the same store);
  - **(c)** `send` and `undo` during a review throw `busy`, and `review` during a run throws `busy`;
  - **(d)** Review again replaces the old review;
  - **(e)** a failed or cancelled review keeps the old one and adds no usage;
  - **(f)** `totalCostUSD` includes the review cost.
- Verify: `swift test --filter 'AgentChatReview|AgentChat'`

**6. Presentation: availability and the Fix these prompt.** File: `AgentChatPresentation.swift`, or a new `AgentReviewPresentation.swift`.
- `AgentReviewButtonState.state(request:thread:endExists:isBusy:reviewingIndex:)` → `hidden | review | reviewAgain | running`.
  - Hidden when: the outcome is `answered`, the project didn't change (`changedProject` limited to messages between this request's `firstMessageIndex` and the next request's, adapted from `AgentReply.swift:51`), there is no `snapshotID` or end, or anything is busy and this request isn't the one under review.
- `AgentReviewFixPrompt.make(requestNumber:findings:selected:)` gives a numbered list: `[high] File.swift:42 — problem Fix: fix`.
- Tests: each visibility rule; a deselected finding is excluded; with no findings selected the result is nil.
- Verify: `swift test --filter AgentReviewPresentation`

**7. Session and UI.** Files: `host/Sources/Agent/AgentChatSession.swift` (`review(_:)`, `cancelReview()`, `reviewError[index]`) and `host/Sources/UI/AgentChatHistory.swift`.
- The button sits next to `AgentRetryButton` in `AgentOutcomeRow`/`AgentLatestOutcomeRow`.
- New `AgentReviewSection.swift`:
  - a list of findings, each with a severity badge and a toggle (view-local `@State` deselected set);
  - "No problems found";
  - tokens and cost;
  - Cancel while running;
  - an inline error with Retry;
  - **Fix these**, which calls `session.send(prompt)`.
- TDD exception: this is UI styling and glue. It is covered by steps 6 and 8.
- Verify: `heavy` app build (run in the background).

**8. Simulator e2e and screenshots.**
- New `host/Sources/AgentChatReviewE2E.swift`, flag `-agent-chat-review-e2e`. Scripted backend: request writes a file → Review → `report_findings` with 2 findings → deselect 1 → Fix these → a new request whose prompt contains only the selected finding.
- New verdict `AgentChatReviewE2EVerdict.swift`, with unit tests. Add a case to `scripts/sim-agent-chat-e2e.sh`.
- Demo scenes `agent-chat-review-findings` and `agent-chat-review-clean` in `AgentChatDemo.swift`.
- New `scripts/sim-agent-review-screens.sh`, copied from `sim-agent-retry-screens.sh`. It writes `work/dist/screens/review-*-{light,dark,ax5}.png`.
- Verify: `swift test --filter AgentChatReviewE2EVerdict`, then the two scripts under `heavy`. Shut down the simulator afterwards.

**Integration gate.** Full `swift test` in `host/EditRunKit` under `heavy`, plus all `sim-agent-*` scripts. Review goes to `review.concurrency`, because it touches the lock and thread persistence.

## Risks
- **Thread write race.** The review persists into `thread.requests` while other code also writes the thread. The `isBusy` lock is the only guard, so every mutating entry point must check it. Test (c) covers the main ones; the implementer should grep for every other write.
- **Wire cost.** `ClaudeRequest` always sends `effort: high` and `max_tokens: 64000`, so a 6-turn review on Opus can cost close to a small request. Accepted under the spec, which says to use the chat's model.
- **Partial cancel.** Tokens from completed turns of a cancelled review aren't counted. Recorded as an accepted risk.
- **Disk.** The `.end` copies add sources only (text, small) per changed request. Assets are not copied.
- **Old requests.** Requests saved before this change have no `snapshotID`, so they can't be reviewed. This matches "snapshot gone → hidden".
- **Interrupted requests.** A request that was killed and abandoned never reaches `finishRequest`, so it has no end and no Review button.

## Open questions for the orchestrator
1. **Review the end snapshot, not the live project?** My recommendation is the end snapshot: an older request's files may have changed since. This contradicts "same executors". `GrepFiles` is still shared.
2. **Chat total.** The spec says review cost is "counted in the chat total", but no chat total exists today. Options: add a total line to the chat (adds scope), or ship `totalCostUSD` as a computed value only. I recommend computed only, and telling Evan.
3. **Which outcomes get a Review button?** I plan to show it on any non-answer request that changed the project, including stopped and turn-limit ones. Those are the requests most likely to have bugs.

## Resolved (orchestrator)
1. Review the request's **end snapshot** via `ReviewToolExecutor`, not the live project (the spec's "same executors" means same tool specs/GrepFiles; correctness for older requests wins).
2. Chat total: ship `AgentThread.totalCostUSD` computed only; no new UI. Review tokens/cost are shown on the Review section. Told Evan.
3. Review button on any non-Answer request that changed the project, including stopped/turn-limit/error outcomes.
4. Keep the nudge approach for `report_findings` (forced `tool_choice` is incompatible with thinking).
