# Plan: background agent + Live Activity

Spec (source of truth): `docs/specs/2026-12-04-background-agent.md`. Save this plan as `docs/plans/2026-12-04-background-agent.md`.

Paths:
- `ERK = host/EditRunKit/Sources/EditRunKit/Agent`; tests go in `host/EditRunKit/Tests/EditRunKitTests/Agent`.
- `BG = host/Sources/Background` (new).
- `ACT = host/OnDeviceSwiftActivity` (new widget extension).

Conventions follow `docs/plans/2026-12-04-agent-questions.md`.

## Apple API findings (verified 2026-12-04) that change the spec
1. **The system already shows a Live Activity for a `BGContinuedProcessingTask`.** The class docs say: "The system displays the progress of this task in a Live Activity and a person can cancel it through the interface." Our ActivityKit activity would be a second one on the lock screen while the task runs. Phase 0 records what this looks like; see Open question 1. ([BGContinuedProcessingTask](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask))
2. **One handler per wildcard pattern is refused.** Registering one handler for `….agent.*` and then submitting `….agent.<id>` crashes with "No launch handler registered". DTS says to register the exact identifier immediately before each submit, as a pair. Registering an identifier twice in one process is not safe. **Deviation:** the identifier becomes `<bundle id>.agent.<project id>.<submission n>`, still under the wildcard `studio.blackpaw.ondeviceswift.agent.*`, so a resume can submit again. ([forum 799126](https://developer.apple.com/forums/thread/799126), [forum 796944](https://developer.apple.com/forums/thread/796944))
3. **Progress must keep moving.** Docs: "The system prioritizes the termination of tasks that reflect minimal or no progress." Developers report cancellation after about 20 s without a unit increment while backgrounded. DTS called that unexpected, but it's the observed behaviour. The spec's "indeterminate during builds" and "per turn" progress could stall for longer than 20 s. Plan: sub-unit ticks within a turn (see A3). Phase 0 measures the spec's exact design first. ([long-running tasks article](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados), [forum 796944](https://developer.apple.com/forums/thread/796944))
4. **Submit strategy.**
   - `.fail` cancels the task right away if the system can't run it. We use `.fail`, so a refusal gives foreground-only behaviour at once, as the spec wants.
   - A `.fail` cancellation may arrive as an expiration while the app is still foreground. Rule: **an expiry while foreground means "Background not available" and does not cancel.** An expiry while backgrounded is treated as Cancel.
   - Swiping the app away in the app switcher cancels the task with no callback (docs note). That case is handled by resume-on-load plus cleaning up stale Live Activities at launch.
5. **Builds in the background can kill the whole app.** The compiler runs in-process, so a background jetsam kill takes the host down rather than producing a build failure. The spec's "surfaces as a normal build failure" holds only for errors thrown inside the build. For a kill, the next launch's `resolvingTail` closes the request. Phase 0 records memory footprint per build and detects kills.
6. **ActivityKit.**
   - A Live Activity can only be requested in the foreground. It can be updated or ended from the background while the app has runtime.
   - Attributes plus state must stay ≤ 4 KB. `.after(now+15 min)` is allowed (cap 4 h). It needs `NSSupportsLiveActivities` = YES.
   - Every presentation is required: lock screen, compact, minimal, expanded.
   - On launch, end activities left over from a dead process. ([Displaying live data](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities))
7. **Info.plist.**
   - `BGTaskSchedulerPermittedIdentifiers` = `["studio.blackpaw.ondeviceswift.agent.*"]`.
   - No source I found says whether `UIBackgroundModes: processing` is required for continued processing. We add it to be safe; Phase 0 records whether submission works.
   - GPU entitlement: not needed.

## Repo facts that shape the plan
- **Deployment target and build.**
  - The deployment target is iOS 17 (`host/project.yml:5`), so background code sits behind `@available(iOS 26, *)`.
  - The device IPA is a **Release** archive (`scripts/build-device-ipa.sh:14-21`). Launch flags aren't available on device, so the Phase 0 entry point has to be in-app UI, not a `-flag`.
- **Signing.** `scripts/package-ipa.sh:20-27` signs each `PlugIns/*.appex` with `host/<Name>/<Name>.entitlements`, so the widget needs that file (an empty dict is enough).
- **Run sharing.**
  - `RunsExporter.swift:5-38` exports a fixed list of filenames, so new record files have to be added to it.
  - It already omits `progress.jsonl`. I'm leaving that out of scope and noting it as a follow-up.
- **Runner and chat.**
  - `AgentRunner.phase` is `@Observable` with no callback (`AgentRunner.swift:80-98`). The session observes it with `withObservationTracking` (`AgentChatSession.swift:320-340`).
  - Wall time = carried + elapsed − `askingSeconds` (`:114-120`).
  - `resolvingTail` resumes only a lone `ask_user` tail (`AgentThreadTail.swift:62-70`). Every other dangling tail, or a stale `pendingRequest`, becomes a cancelled summary.
- **Builds and UI.**
  - `AgentBuildAdapter.build` passes no `onPhase` (`AgentBuildAdapter.swift:26`), so build sub-phases never reach the runner.
  - The sheet is presented from `ProjectView` (`isShowingAgent`, `ProjectView.swift:30,62`).
  - `.onOpenURL` currently goes straight to `runtime.handleOpenURL` (`App.swift:33`) under the existing `ondeviceswift` scheme.
- **Test helpers.** `ScriptedBackend` has no delays; `.hang` only.

## Crash-monitoring interfaces assumed (check when that branch merges)
- **A1.** It adds a host-injected run handler on `AgentRunner`, like `AgentQuestionHandler`, for example `AgentRunHandler = @MainActor (AgentRunRequest) async throws -> AgentRunResult`. It is used for both the `run` tool and the runner-initiated final check.
- **A2.** It excludes the whole handler await from wall time, not only the watch window. If it excludes only the window, Chunk B adds `waitingSeconds` around the gate wait.
- **A3.** `run` can share a turn with other tools, so results gathered earlier in that turn are still in memory (`pendingResults`) when `run` starts.
- **A4.** The final check runs after the agent's end-turn message. Its result is appended as a user tool-style message.

If the real names differ, Chunk B adapts. The design (a gate awaited just before the run handler) doesn't change.

## Chunk 0: Phase 0 device spike (self-contained; ships before crash monitoring)
Branch `background-phase0` from main. It touches no runner, chat or tool code.

**0.1 Shared activity model (new SPM target, pure).**
- `host/EditRunKit/Package.swift` gets a library target `AgentActivityModel` with no dependencies.
- Types:
  - `AgentActivityAttributes {projectID, projectName, symbol, tintHex}`
  - `AgentActivityState {phase: Phase, turnsUsed, turnCap, lastBuild: BuildBadge?, line}`
  - `Phase` is `thinking | editing | building | asking | readyToTest | done | failed | stopped`.
  - All are Codable, Hashable and Sendable.
- `host/Shared/AgentActivityAttributes+ActivityKit.swift` holds a one-line `ActivityAttributes` conformance and is compiled into both the app and `ACT`. EditRunKit stays free of ActivityKit, so `swift test` still runs on macOS.

**0.2 Widget extension `OnDeviceSwiftActivity`.**
- `ACT/ActivityBundle.swift`: `@main` WidgetBundle.
- `ACT/AgentLiveActivity.swift`: `ActivityConfiguration` with plain lock-screen, compact, minimal and expanded layouts showing phase, turns and line. `widgetURL` is `ondeviceswift://agent/<projectID>`.
- `ACT/OnDeviceSwiftActivity.entitlements`: empty dict.
- `project.yml`:
  - New app-extension target (iOS 17), bundle id `studio.blackpaw.ondeviceswift.OnDeviceSwiftActivity`, Info with `NSExtensionPointIdentifier = com.apple.widgetkit-extension`, sources `ACT` + `host/Shared`.
  - The app depends on it (default embed, same as LiveProcess) and gets `host/Shared` as a source.
  - App `info:` gains `NSSupportsLiveActivities: true`, `BGTaskSchedulerPermittedIdentifiers: [studio.blackpaw.ondeviceswift.agent.*]` and `UIBackgroundModes: [processing]`.

**0.3 Live adapters, reused later behind protocols.**
- `BG/ContinuedProcessingTaskRunner.swift` (`@available(iOS 26)`):
  - `submit(projectID:title:subtitle:)` registers the exact identifier, then submits with `.fail`. It returns a handle or a typed refusal.
  - The handle exposes `progress`, `update(title:subtitle:)`, `onExpire` (hopped to main), `complete(success:)`, and timestamps for launch, expire and complete.
- `BG/LiveActivityController.swift`:
  - `start` checks `areActivitiesEnabled` and catches errors, so it never throws to callers.
  - `update` is coalesced to ≥ 1 s with the latest state winning. `end(final, dismiss: .after(+15 min))`.
  - `endOrphans()` runs at launch.

**0.4 The spike: `BG/BackgroundSpike.swift` plus a Settings entry.**
- **Scenario.**
  - It uses a scratch project, an `AgentChat` from `AgentKit`, and the real `BuildService` through the same wrapper as `AgentChatE2E.swift:354`.
  - The `ScriptedBackend` script is N rounds (default 10) of `write_file`, a variant that forces a recompile, then `build`.
  - The backend is wrapped in a host-only `DelayingBackend` (default 8 s per turn) that also sends one plain `GET https://api.anthropic.com/` per turn. It sends no key and no user data. A 404 still proves the network works in the background.
  - The default run is about 2.5–3 min. A "long" option runs 30 rounds.
- **Mirroring.**
  - Observe `runner.phase` and drive the task and the activity.
  - Progress uses the spec's model: turns out of the cap, indeterminate during `.building`.
  - A toggle switches to "tick mode", which adds 1 unit per second during long phases, so the spike can compare both against finding 3.
- **Pause step.**
  - After the last build, the spike completes the task (success), moves the activity to `readyToTest`, and posts the "ready to test" notification. Notification permission is requested at spike start.
  - On return to foreground (`scenePhase` active), it submits a new task, runs one more build, and finishes as `done`.
- **Record.**
  - Files go in `Documents/runs/<ts>-bgspike/`: `bgspike.jsonl` is appended per event so a kill keeps the data; `bgspike.json` is the summary.
  - Events: submit result or error, launch handler time, phase changes tagged with app state, each build's duration, app state and `phys_footprint`, progress samples, expiry time, task completion, activity start/update/end results, `areActivitiesEnabled`, notification authorization, and network probe status and latency.
  - `RunsExporter` adds both filenames.
- **UI.**
  - Settings → Diagnostics → "Background spike" has two buttons: **Run (stay here)** for the foreground baseline, and **Run, then leave the app**. It has a long/tick toggle and shows the last summary.
  - If the last run has no `finish` event, it says "Last run ended early (app killed?)".
  - The entry is in Release builds because the IPA is Release. It's removed in Chunk D, or kept under Diagnostics if Evan wants.

**0.5 Pure summary (the failing test this chunk starts from).**
- `ERK/BackgroundSpikeSummary.swift`: `summarize(events) -> {submitted, refusedReason?, bgSurvivalSeconds, fgBuildMedian, bgBuildMedian, expiredAt?, killed: Bool, activityUpdates, peakFootprintMB}`.
- Tests in `BackgroundSpikeSummaryTests`:
  - a foreground-only run;
  - a background run with an expiry;
  - a run with no finish (killed);
  - a refused submit;
  - mixed foreground/background build medians.
- The spike glue itself is a TDD exception (prototype).

**Verify:**
- `cd host/EditRunKit && swift test --filter BackgroundSpikeSummary`
- `cd host && xcodegen generate`
- Simulator Debug build under `heavy` (background). Run the spike in the simulator and record whatever the simulator does with submission; refusal is acceptable there.
- `heavy scripts/build-device-ipa.sh` (background).
- `unzip -l <ipa> | grep OnDeviceSwiftActivity.appex`
- `codesign -d --entitlements - <appex>`
- `plutil -p` on the app's Info.plist for the three keys.
- Hand off the IPA via Drive (as in Stage 2).

**Evan's device checklist:**
1. SideStore installs and registers 3 App IDs. The free-account quota is 10 per 7 days.
2. Run the foreground baseline.
3. Run, then leave the app and lock the phone. Builds should complete, the activity should update, and the task should last ≥ 2 min.
4. The "Ready to test" notification arrives, and tapping it returns to the app.
5. Note whether two Live Activities show (finding 1).
6. Share runs.

**Gates:**
- `review` on the spike diff before the IPA (bar below).
- Evan gives GO or NO-GO. NO-GO switches to the spec's `beginBackgroundTask` fallback (about 30 s, "Paused, open to continue"); re-plan Chunks C–D.
- docs/history/RESULTS.md gets a Phase 0 section: verdict, background vs foreground build medians, survival time, expiries, kills, footprint.

## Chunk A: pure presentation and policy (EditRunKit; after crash monitoring merges, on branch `background-agent`)
- **A1. `ERK/AgentActivityMapping.swift`.**
  - `state(runnerPhase:progress:caps:lastBuild:pause:) -> AgentActivityState`.
  - Mapping: thinking→thinking; a `write_file` or `delete_file` tool→editing; building→building; asking→asking; run pause→readyToTest; finished(succeeded)→done; failed→failed; cancelled in background→stopped.
  - The line comes from the log digest, for example "Building… 2 errors fixed", truncated to 60 characters.
  - Tests: one per phase; state plus attributes encode to < 4 KB with worst-case strings.
- **A2. `ERK/ActivityUpdateCoalescer.swift`** (injected clock and scheduler).
  - The first update is sent at once. Updates within 1 s collapse to the latest, sent at the boundary. A terminal phase is sent immediately and cancels any pending update. A duplicate state is dropped.
  - Tests use a fake clock. None sleep.
- **A3. `ERK/BackgroundProgressModel.swift`.**
  - `total = turnCap × 100`, `completed = turns × 100 + sub`.
  - `sub` goes up 1 per coalesced stream delta or build phase, up to 99. A new turn resets it to 0.
  - Indeterminate is reported only if Phase 0 shows it doesn't trigger expiry. That is a switch, `indeterminateDuringBuilds`, set from the Phase 0 verdict.
  - Tests: values never decrease within a request; a resumed request continues from its saved turns.
  - Feeding build sub-phases needs `AgentBuildAdapter` to pass `onPhase`; that's in Chunk D.
- **A4. `ERK/AgentNotificationPolicy.swift`.**
  - `decide(event, appIsForeground) -> AgentNotification?` covers question, readyToTest, done(summary line) and failed.
  - Nothing fires while foreground. Progress, stopped and cancelled never fire.
  - The thread id is the project id. The payload carries the deep link.
  - Table-driven test.
- **A5. `ERK/AgentDeepLink.swift`.** Parses and builds `ondeviceswift://agent/<projectID>`. Every other URL returns nil, so it still goes to `runtime.handleOpenURL`. Tests: round-trip; foreign hosts and paths return nil; a malformed id returns nil.

**Verify:** `swift test --filter 'AgentActivityMapping|ActivityUpdateCoalescer|BackgroundProgress|AgentNotificationPolicy|AgentDeepLink'`

## Chunk B: pause for run and final check, plus persistence (`review.concurrency`)
- **B1. Runner foreground gate.**
  - `AgentRunner.init` gains `foregroundGate: AgentForegroundGate?`, a protocol with `@MainActor func waitUntilReady(for: PauseReason) async throws`. nil (evals, one-shot runs) means no wait.
  - Before calling the run handler (A1), for both a `run` tool call and the final check, the runner does the following:
    1. Sets `phase = .paused(.run | .finalCheck)`.
    2. Checkpoints. For a `run` tool call this includes the in-memory `pendingResults` (A3).
    3. Awaits the gate. Time spent waiting is excluded from wall time (A2) and adds no turns.
    4. Calls the handler.
  - Cancelling while waiting returns `.cancelled` through the existing `closeThread`.
- **B2. Pending record generalisation.**
  - `AgentPendingRequest` gains `waitingFor: AgentPause`: `.answer` (the default when the key is absent, so old files decode), `.run(toolUseID, seconds, partialResults: [ToolResultBlock])` or `.finalCheck`.
  - `AgentChat.checkpoint` writes the record for `.asking` and for `.paused`.
- **B3. `resolvingTail`.**
  - **Lone `run` tail:** the trailing assistant message's open calls are the `run` call plus calls already answered in `partialResults`, and the record is `.run`. This is resumable: on resume the partial results are kept and the check runs again.
  - **Final check:** the thread ends with the end-turn assistant text and the record is `.finalCheck`. This is resumable.
  - Every other case behaves as today.
- **B4. Resume path.**
  - `AgentChat.resumePaused()` handles the no-live-runner case. It builds a new runner from `progress` and keeps the request index, `firstMessageIndex` and `startedAt` (same pattern as `answer`). It then runs the gate and the check, and continues.
- **B5. Expiry is Cancel.**
  - `AgentChat.cancel(reason: .user | .backgroundExpired)`. For the background case it appends `AgentLogEntry.Kind.stoppedInBackground`.
  - Add the presentation row "Stopped in background" (symbol `moon.zzz`) and a golden-fixture codec test for the new kind.

**Failing tests** (`AgentRunnerPauseTests`, `AgentChatPauseTests`, `AgentThreadTailTests`), all with a fake gate and `FakeClock`:
- A `run` waits on a closed gate. The phase is `.paused(.run)`, the checkpoint holds the partial `write_file` result, and the backend has made exactly N requests.
- The fake clock advances 600 s while paused. After the gate opens, `turns` is unchanged and `wallTimeSeconds` excludes the 600 s.
- The same two checks for the final check.
- **Reload while paused for a run:** a new `AgentChat` loads it, resumes, and the next backend request has the partial result plus the run result in one user message. The summary keeps index 0 and turns continue.
- Cancel while paused leaves a thread that passes codec validation.
- `.backgroundExpired` adds the log row.
- An old `thread.json` with a pending ask decodes as `.answer`.

**Verify:** `swift test --filter 'AgentRunner|AgentChat|AgentThread'`

## Chunk C: background coordinator (EditRunKit, `@MainActor`; `review.concurrency`)
**C1. Protocols.**
- `ContinuedProcessingScheduling`: `submit(id, title, subtitle) throws -> ContinuedTaskHandle`. The handle has `setProgress(completed, total)` (`total < 0` means indeterminate), `update(title, subtitle)`, `onExpire`, and `complete(success)`.
- `AgentActivityPresenting`: `start(attrs, state) -> Bool`, `update`, `end(state)`.
- `AgentNotifying`: `requestAuthorizationOnce()`, `post(AgentNotification)`.
- `AppLifecycleObserving`: `isForeground` (observable).

**C2. `AgentBackgroundCoordinator`.** Created per session and fed the runner's phase, progress and log, plus lifecycle and sheet visibility. It implements `AgentForegroundGate`: ready means foreground and the project's agent sheet visible. It does the following:
- **Request start (foreground):**
  - Request notification permission once (a flag in injected `UserDefaults`).
  - Submit with identifier `…agent.<pid>.<n>`. If refused, log "Background not available" and carry on.
  - Start the Live Activity.
- **Phase changes:** update the task's title and subtitle and progress (A3), and send activity updates through the coalescer (A2).
- **Pause:** the app is backgrounded while the request is asking or `.paused`. This includes the user leaving while a foreground ask is open; see Q3.
  - Complete the task with `success: true`.
  - Move the activity to asking or readyToTest.
  - Post the notification (A4).
- **Resume (foreground and the pause ends):** submit a new task.
- **End:** complete the task with `success = (outcome == .succeeded)`, end the activity with its final state, and post done or failed if backgrounded.
- **Expiry:** while backgrounded it calls `chat.cancel(reason: .backgroundExpired)`. While foreground it only logs.

**Failing tests** (`AgentBackgroundCoordinatorTests`, fakes plus ScriptedBackend through a real `AgentChat`):
- A refused submit still lets the request succeed in the foreground, and the log has the note.
- Background expiry gives `.cancelled`, a valid thread and the stopped row.
- Foreground expiry doesn't cancel.
- **Ask while backgrounded:** the task is completed, the notification is "<Project> has a question", the activity is asking, and answering submits task #2 with a new identifier.
- **Run while backgrounded:** readyToTest. The gate stays closed until foreground plus sheet visible. Then the check runs and the request finishes. Turns and wall time are unchanged.
- No notifications while foreground.
- Activity start fails, and the request is unaffected.
- The request index is kept across a pause.

## Chunk D: host wiring and UI (UI styling is a TDD exception; verified in the simulator)
- **D1. Live adapters.** Move `BG/*` from Chunk 0 behind the C1 protocols (`@available(iOS 26)`; on older iOS the scheduler always refuses). Add `UNUserNotificationCenter` and lifecycle adapters.
- **D2. `AgentChatSession`.**
  - Owns a coordinator (one per project session, reused across requests; it calls `requestStarted()` before each send and `observe(_:)` on the request's runner) and passes it as `foregroundGate`. Task identifier numbers come from an injected `AgentSubmissionCounter` whose live default is one process-wide instance, so identifiers never repeat across coordinators or requests (the system registers each identifier once per process).
  - `AgentBuildAdapter.build` forwards `onPhase` so the sub-progress ticks work.
  - `AgentChatSheet` reports `onAppear`/`onDisappear` visibility to the session.
  - The idle timer behaves as for asks while paused.
- **D3. Deep links.**
  - `App.swift`'s `.onOpenURL` tries `AgentDeepLink` first, then falls back to `runtime.handleOpenURL`.
  - A `UNUserNotificationCenterDelegate` routes taps the same way.
  - The router opens the project and sets `presentsAgent`.
  - At launch, `endOrphans()` runs after the startup sweep.
- **D4. Full layouts and screenshots.**
  - Live Activity views (icon, tint, phase, turn ring, line, build badge) go in `host/ActivityUI/`, compiled into both the app and `ACT`.
  - A `-ui-demo agent-activity` scene renders lock-screen, expanded, compact and minimal mock frames.
  - `scripts/sim-agent-activity-screens.sh` writes `work/dist/screens/agent-activity-{light,dark}.png`.
  - Remove the spike entry, or keep it under Diagnostics if Evan says so.

**Verify:** `xcodegen generate`, then a simulator build under `heavy` (background), then the screens script.

## Chunk E: simulator end-to-end
- A `-agent-chat-e2e-background` flag injects a scripted lifecycle plus a recording scheduler, presenter and notifier.
- **Scenario:**
  1. Background during a request.
  2. Pause on an ask. The ask notification is recorded.
  3. Foreground and answer. Submission #2 is recorded.
  4. Background again.
  5. `run` pauses (readyToTest).
  6. Foreground and sheet visible, so the check runs (`StubGuestRuntime`, healthy).
  7. Done while backgrounded, so the done notification fires.
- `AgentChatE2EVerdict` gains `BackgroundObservation`. It checks the phase transition sequence, exactly 3 notifications (question, readyToTest, done), task submissions and completions paired, the activity ended as done, and a single request summary with continuous turns. The verdict is written test-first in `AgentChatE2EVerdictTests`.

**Verify:** `heavy scripts/sim-agent-chat-e2e.sh` (background) prints `AGENT CHAT E2E PASS`. Post the screenshots and the e2e JSON to Evan.

## Chunk F: device verdict
- `heavy scripts/build-device-ipa.sh` and the Drive handoff.
- Evan runs the spec's device script.
- docs/history/RESULTS.md section: Phase 0 verdict, background vs foreground build timings, device verdict, expiries, kills.

## Review gates (bar: fix P0/P1 and anything a real user can hit; record the rest as accepted risks)
- 0 → `review`, before the IPA.
- A, D, E → `review`.
- B, C → `review.concurrency` (gate, continuation and cancel races, persistence integrity).
- One re-review, of the fix delta only, when a round finds a P0/P1.
- The full EditRunKit `swift test` and the simulator e2e run once at the merge gate, under `heavy`.

## Accepted risks (Chunk D/E review)
- **Another sheet blocks the gate.** A run waits for the app to be open on the project's agent sheet. If another sheet or cover is presented over it (the Lab, Settings, the guest), the sheet isn't visible and the run keeps waiting until the user closes that one; the Live Activity keeps saying "Ready to test". Rare, and the user is already in the app.
- **Tint hex is light-mode only.** The activity's tint travels as the iOS system colour's light-mode sRGB value; in dark mode the icon keeps the light-mode shade. It is still legible, and the widget has no access to the app's appearance-aware colours.
- **Icon fixed per session.** The activity's symbol and tint are read when a chat session is created, so a `set_app_icon` during a chat shows from the next session.

## Dispatch sizing
- 0: `implement`, medium.
- A: `implement`, medium.
- B: `implement`, high.
- C: `implement`, high, after B.
- D: `implement`, medium. The activity layouts go to `implement.design` only if Evan wants a design pass.
- E: `implement`, medium.
- A runs in parallel with B.

## Risks and open questions
1. **Two Live Activities (finding 1).** While the task runs, the lock screen would show the system's activity and ours. Options:
   - (a) Keep both.
   - (b) Start ours only on a pause or at the end. The system one covers running, and ours carries readyToTest, asking, done and failed.
   - (c) Drop ours and rely on the system activity plus notifications.

   Recommendation: decide from Phase 0. If the duplicate looks bad, choose (b).
2. **The progress stall heuristic (finding 3)** may cancel tasks during long turns or builds. A3's sub-ticks are a plan deviation. Phase 0 compares the spec's model against tick mode.
3. **The user leaves during a foreground ask.** I read this as a pause too (task completed, question notification), because a running task with no progress risks being killed. The spec only describes asks that start while backgrounded.
4. **A kill while paused for a run.** A suspended host with a large footprint is a likely jetsam target, so this is realistic. The plan persists `partialResults` (B2) so the request resumes. This reverses the trade-off the questions plan made for asks (Finding 2). The alternative is accepting cancellation on a kill.
5. **Background jetsam during a build** (finding 5) kills the app, not just the build. The request is then closed on the next launch as cancelled ("Not run"), not as a build failure. Is that acceptable, or does the spec wording need updating?
6. **Identifier suffix (finding 2)** differs from the spec's `<bundle>.agent.<project id>`.
7. **`UIBackgroundModes: processing`** is added without confirmation that it's needed. Phase 0 can test without it if Evan wants a minimal plist.
8. **Crash-monitoring assumptions A1–A4.** Chunk B is written against them. Check them on rebase.
9. **Spike UI in Release builds** until the Phase 0 verdict. Remove it or keep it under Diagnostics?
10. **App ID quota.** A third App ID on a free account counts against 10 per 7 days. Evan should install Phase 0 when he has room in the quota.
11. **Follow-up, not in scope.** `RunsExporter` doesn't export `progress.jsonl` today.

## Orchestrator resolutions (2026-12-04)
1. Q1, two Live Activities: decided after Phase 0, from what Evan sees on the device. Option (b) is the default if the duplicate looks bad.
2. Q2: as planned. Phase 0 compares the spec's progress model with tick mode, and Chunk A3 follows the result.
3. Q3: accepted. Leaving the app during a foreground ask counts as a pause.
4. Q4: accepted. `partialResults` are persisted so a run pause survives a kill.
5. Q5: accepted. A background jetsam kill during a build closes the request as cancelled on the next launch. The spec has been amended to say so.
6. Q6: accepted. The identifier gets a per-submission suffix. The spec has been amended.
7. Q7: keep `UIBackgroundModes: processing`.
8. Q9: the spike stays under Settings → Diagnostics until the Phase 0 verdict, then Chunk D removes it.
9. Q8, Q10, Q11: noted. Check A1–A4 when rebasing onto crash monitoring. `progress.jsonl` export stays a follow-up.
