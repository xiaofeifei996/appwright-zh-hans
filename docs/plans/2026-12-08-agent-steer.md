# Plan: steering the agent mid-run (spec `docs/specs/2026-12-08-agent-steer.md`)


**Path corrections to the brief:** the runner, chat and thread files are in `host/EditRunKit/Sources/EditRunKit/Agent/`, not `host/Sources/Agent/`. The composer is in `host/Sources/UI/AgentChatSheet.swift:246-274`, and log rows are built in `AgentLogPresentation.swift`.

## Design summary
- The runner owns the queue: `AgentRunner` (@MainActor @Observable) gets `public private(set) var queued: [QueuedNote]`, where `QueuedNote { id: UUID; text: String }`.
  - `enqueue(_:) -> UUID?` is refused when the runner is idle, finished or `.asking`.
  - `withdraw(id)` takes a message back.
  - `takeQueued() -> [QueuedNote]` drains the queue.
  - The session reaches all of this through `chat.currentRunner`. No new closures or injection needed.
- Delivery uses one hook at the boundary, so the edit stays small even after the edit_file / context-trimming change lands. In `runCalls`, just before `messages.append(AgentMessage(role: .user, content: pendingResults))` (`AgentRunner+Tools.swift:83`), call `deliverQueued()`. It lives in a new file, `AgentRunner+Steer.swift`, and:
  - appends `.text(Self.steerFrame(joined))` to `pendingResults`;
  - appends a log entry `.userAdded(text:)`.
  - Because `resume(from: .run)` also goes through `runCalls`, resumed runs get delivery for free.
- The session owns what happens after the run.
  - If the run finished with messages still queued, it sends them as the next request.
  - On cancel, the queued text goes back to the composer.

## Steps

**1. Runner queue and delivery at the boundary**
- Files:
  - new `AgentRunner+Steer.swift`: queue, `enqueue`/`withdraw`/`takeQueued`, `steerFrame`, `deliverQueued`
  - one call added in `AgentRunner+Tools.swift`
  - `AgentLogEntry.Kind.userAdded(text: String)`
- Failing tests, in new `Tests/EditRunKitTests/Agent/AgentRunnerSteerTests.swift`. They queue mid-run through the `wrap:` backend hook in `AgentRunnerTests.makeRunner`: a wrapper that calls `runner.enqueue` when turn N is requested.
  - (a) A message queued during turn 1 shows up in turn 2's request. It is in the same user message as the tool results, after them, as text starting with "The user added this while you were working:".
  - (b) Two queued messages are joined in send order, and the log has one `.userAdded` row, placed after that round's tool rows.
  - (c) A withdrawn message is never delivered.
  - (d) `enqueue` returns nil while `phase == .asking` and after the run finishes.
- Verify: `cd host/EditRunKit && swift test --filter AgentRunnerSteerTests`

**2. Final turn and cancel leave the queue undelivered**
- Files: `AgentRunner+Steer.swift` only. The runner never auto-sends; it just leaves `queued` in place when the run ends.
- Failing tests:
  - (e) A message queued during the final end-turn turn is still in `runner.queued` when the outcome is `.succeeded`, and it is not in `messages`.
  - (f) After cancel during a tool, `queued` still holds the text and `closeThread` didn't absorb it.
- Verify: same filter.

**3. Exhaustive switches and presentation of the new kind**
- Files:
  - `AgentRunFiles.swift:51` (summary line `user added: "<first 60 chars>"`)
  - `AgentLogPresentation.swift` (a "You" row with the text)
  - `AgentActivityMapping.swift` (no change to the activity; confirm the default branch)
  - `AgentRunStepsText`, `AgentE2EStepsEvidence` if their switches are exhaustive
- Failing test: `AgentChatPresentationTests` or `AgentRunStepsTextTests`. A `.userAdded` entry presents as a "You" row and the Live Activity status is unchanged.
- Verify: `swift test --filter 'AgentChatPresentation|AgentRunStepsText'`

**4. Codec and persistence**
- Files: none expected, since synthesized Codable covers the new case and old data never contains it. Edit `AgentThread.swift:83` `init(from:)` only if summary logs decode by hand.
- Tests:
  - Failing round-trip test in `AgentThreadCodecTests`: a thread whose `requests[].log` has `.userAdded` and whose messages hold a `[toolResult…, text]` user message encodes and decodes equal.
  - Old-chat test: a fixture JSON saved before this change still loads. This one passes from the start, so it is a regression guard, not TDD.
- Optional: `transcriptLog(from:)` (`AgentInterrupted.swift:28`) rebuilds `.userAdded` rows from user text blocks carrying the frame prefix, so interrupted requests show them. Failing test in `AgentChatInterruptedTests`.
- Verify: `swift test --filter 'AgentThreadCodec|AgentChatInterrupted'`

**5. Chat and session wiring**
- `AgentChatSession`:
  - `steer(_ text:)` accepts only when `isRunning && !isReviewing && pendingAsk == nil` and calls `chat.currentRunner?.enqueue`.
  - `withdrawSteer(id)` takes a message back.
  - `queuedSteer` exposes `runner.queued` for the UI.
  - In `complete(_:)`, if the runner still has queued text and the outcome qualifies, `send(joined)` after `finish()`. Recommended rule for "qualifies": succeeded, answered or ended without a build.
  - `cancel()` moves the queued text into a new `returnedDraft: String?`, which the sheet consumes.
  - `isEditorLocked` (:85) is unchanged; it governs file editing, not the composer.
- Failing tests, in `AgentChatTests`:
  - (g) A chat run whose runner ends with a queued message leaves `currentRunner.queued` readable after `send` returns.
  - (h) Cancelling via `chat.cancel` keeps the queue intact.
  - The session is in the app target, with no unit tests today; its auto-send and draft-return behavior is covered by the step 7 E2E.
- Verify: `swift test --filter AgentChatTests`

**6. Composer and pending bubble UI** (TDD exception: view code, checked by screenshots)
- `AgentChatSheet.swift`:
  - Placeholder is "Add to this request" while `isRunning && !isReviewing`.
  - The send guard (:274) routes to `steer` while running.
  - The attachment menu is disabled while running.
  - The composer is disabled during a review.
  - While `ask_user` waits, the composer keeps today's behavior.
  - `onChange(of: session.returnedDraft)` fills `draft`.
- `AgentChatHistory.swift`: under the live request card, pending bubbles with the caption "Sends at the next step" and an × button labeled "Remove queued message". Delivered entries render via step 3.
- Verify: `heavy scripts/build-host.sh`, run in the background.

**7. Demo scenes, E2E and screenshots**
- Add `UIDemo.Scene` cases `agent-chat-steer-queued` and `agent-chat-steer-delivered`, seeded in `AgentChatDemo.swift`.
- New `scripts/sim-agent-steer-screens.sh`, cloned from `sim-agent-reply-screens.sh` (light, dark, AX5). It writes `work/dist/screens/steer-<scene>-{light,dark,ax5}.png`.
- New `AgentSteerE2E.swift` plus `scripts/sim-agent-steer-e2e.sh`, modelled on the steps E2E, using the stub backend. The flow sends mid-run, then asserts:
  - a pending bubble appears;
  - after the next tool round, a "You" row is in the log;
  - the stub saw the framed text.
  - A second case queues during the final turn and asserts a next request starts with that text.
  - No live API calls.

## Screenshot scenes
1. `steer-queued`: running card, "Add to this request" placeholder, two pending bubbles with ×, attachment button disabled.
2. `steer-delivered`: step log with a "You" entry between tool rows, composer idle.
3. `steer-ask-waiting`: question cards showing and the composer not in add mode, to check behavior 5.
- Each scene is captured in light, dark and AX5. At AX5, check that the bubble and × wrap without clipping, and that the × is at least 44pt.

## Risks
- **Conflict with edit_file and context trimming.** That change also edits `runCalls` and the message history. Rebase onto it first; the hook is one line. Trimming must not drop or rewrite the steer text block in a `[toolResult…, text]` message. Add a case to its tests if it filters user content.
- **API shape.** Text after `tool_result` blocks in one user message is valid. Strict tool rules don't apply, and no new tools are added.
- **Queue lifetime.** The runner is replaced per request, so the session must read `queued` before `finish()` clears `pending` and before the next `send` swaps `currentRunner`.
- **Pause states.** During `.paused` or `.runningApp` (foreground or network pause) the run is "running". Recommendation: allow queueing then too, with delivery at the next boundary.
- **Downgrade.** An older build reading a chat with `.userAdded` fails to decode it, because synthesized enum decoding rejects the unknown case. Sideloaded builds rarely downgrade; accept the risk and note it.

## Open questions
1. **Auto-send after a failed run.** If the run ended in `apiError`, `turnLimit`, `failedBuilds` or `newChatNeeded`, should queued text be auto-sent, or returned to the composer? Recommendation: return it to the composer.
2. **Nudges.** When the runner appends its own nudge (build-first or crash) and keeps going, should queued text ride along with the nudge? Recommendation: no, wait for the next tool boundary, as the spec says.
3. **Restore after the app is killed.** There's no persisted composer draft today. Recommendation: drop queued text on kill in v1. The alternative is an optional `queuedSteer: [String]?` on the thread, read back into the draft on restore.
4. **"Sends at the next step" wording.** Should it change when the agent is mid-build? Recommendation: keep it fixed.

## Resolved (orchestrator)
1. **Failed runs:** queued text goes back to the composer. It is auto-sent only after succeeded, answered or ended-without-build.
2. **Nudges:** queued text waits for the next tool boundary. It never rides along with a nudge.
3. **App killed:** queued text is dropped in v1. There is no persisted draft.
4. **Caption:** "Sends at the next step" stays fixed.
5. **Pause states** (`.paused` / `.runningApp`): queueing is allowed. Delivery happens at the next boundary.
6. **Downgrade decode risk:** accepted (sideloaded builds rarely downgrade).
7. **Start order:** start only after the edit_file + context-trim branch is merged. Rebase onto it, and make sure trimming never rewrites the steer text block.
