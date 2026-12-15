# Plan: crash monitoring and the agent `run` tool

Spec (source of truth): `docs/specs/2026-12-04-crash-monitoring.md`. Save this plan as `docs/plans/2026-12-04-crash-monitoring.md`.

Paths used below:
- `ERK` = `host/EditRunKit/Sources/EditRunKit`, with tests in `host/EditRunKit/Tests/EditRunKitTests`.
- `LC` = `vendor/LiveContainer`.
- `RT` = `host/Sources/Runtime`.

## Findings that shape the design
1. **Where the guest code goes.** LC is copied source. Our changes are tagged hunks `ondeviceswift P-0n`, listed in `LC/PATCHES.md` and checked by `scripts/vendor-lc.sh --check`. In the guest the order is:
   - `LCBootstrap.m:887`: LC installs its exception handler.
   - `:553-598`: `invokeAppMain` sets up the container and `HOME`.
   - `:610`: guest calls to `NSSetUncaughtExceptionHandler` are rebound to a no-op.
   - `~:705`: the guest is loaded with `dlopen`, which runs its constructors.
   - `:730`: the guest's `main`.

   **Decision:** install capture in a new hunk **P-09**, after `:598` and before `:610`, so it is in place before the guest's constructors run. The NSException record is written from inside LC's handler at `:742` (also P-09), because a guest-installed handler is silently dropped.
2. **The shared file location is the guest data container.**
   - There is no app group. The extension can write only to the container, through its security-scoped bookmark. The host can read the container directly because it is `<hostHome>/Documents/Data/Application/<dataUUID>`.
   - Files go in `<container>/Library/Logs/OnDeviceSwift/<runId>/output.log` and `crash.txt`.
   - Nothing passes a launch id today. The host generates `runId` and passes it as a new `userInfo` key in `AppSceneViewController.m:68-109` (also P-09), plumbed through the `GuestRuntime.launch` spec.
3. **`GuestLauncher.launch` returns at the first scene, not at exit.** Nothing lets a caller await a crash inside a window. Two more facts matter:
   - Back only hides the cover; the guest keeps running.
   - `GuestCoverPresenter` already presents over the agent sheet. It uses UIKit and is driven by `launcher.isShowingGuest`, so presenting needs no new code.
4. **Launch state.** `AgentBuildAdapter.launchRequestBuild()` hands out the build once. `ProjectBuildModel.launch(build:)` is gated by a one-launch-per-build ledger and by `launchesAfterBuild`. A check run must reuse the same launch body without that gate, and must consume the ledger when it leaves the app open.
5. **Tool parameters.** Every tool parameter is a required string (`AgentTools.swift:57-59, :93-95`). `run(seconds?)` needs typed, optional parameters.
6. **The final check fits `finishOrNudge`** (`AgentRunner.swift:464-470`). The nudge already appends a user text message after `end_turn` and continues, and the codec accepts that shape.
7. **The guest capture can't run on the simulator.** To still get a real test of the signal path, the capture core is plain C in an EditRunKit C target. A macOS probe executable then crashes on purpose under `swift test`.

## Chunk A: capture core in C (EditRunKit target `GuestCapture`)
**Step A1: `ERK/../GuestCapture/{include/GuestCapture.h, GuestCapture.c}`**
- **API:**
  - `osw_capture_install(const char *dir)` returns 0 on success.
  - `osw_capture_record_exception(const char *name, const char *reason, const char *const *frames, int n)`.
- **Install:**
  - Create `dir` and open `output.log` and `crash.txt` up front, with `O_APPEND|O_CLOEXEC`.
  - Create a pipe and `dup2` its write end onto fd 1 and 2. Call `setvbuf(stdout, NULL, _IOLBF, 0)` so `print` is not held in a buffer when the process dies.
  - Start a reader thread that copies the pipe into `output.log` until 1 MB, writes `\n[output truncated at 1 MB]\n` once, then keeps draining and discarding.
  - Call `backtrace()` once to warm it up.
  - Set up a 64 KB `sigaltstack`.
  - Install `sigaction` handlers with `SA_SIGINFO|SA_ONSTACK` for SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT and SIGFPE.
- **Handler.** It is async-signal-safe: only `write`, `read`, `backtrace`, `backtrace_symbols_fd`, `signal` and `raise`, with no malloc or stdio.
  1. A `sig_atomic_t` guard: if the handler is re-entered, reset to `SIG_DFL` and raise.
  2. Drain the pipe without blocking into `output.log`, still within the cap.
  3. Write the record with a hand-written decimal/hex formatter: `osw-crash 1\nkind signal\nsignal <n> <NAME>\naddr 0x…\nframes\n`, then `backtrace_symbols_fd` for up to 64 frames, then `end\n`.
  4. `signal(sig, SIG_DFL)` and `raise(sig)`.
- **Exception record.** It is written in normal context: `kind exception`, `name`, `reason` (newlines escaped), `frames`, `end`. LC's handler then aborts, so a SIGABRT record follows in the same file. The parser prefers the exception record.

**Step A2: probe executable `GuestCaptureProbe`** (SwiftPM executable, C)
- `probe <dir> segv|trap|abort|exception|flood|print-then-segv`.
- `exception` calls `osw_capture_record_exception` and then `abort()`, the way LC's handler does.
- Failing tests (`GuestCaptureProbeTests`). Each one launches the probe with `posix_spawn` from the products directory, waits with `waitpid`, then reads the files:
  - the child still dies by the right signal (`WIFSIGNALED`, and SIGSEGV for `segv`);
  - `crash.txt` has the signal, the address and at least 3 frames;
  - `trap` gives SIGTRAP;
  - `exception` gives an exception record followed by a SIGABRT record;
  - `flood` stops at 1 MB plus the marker;
  - output printed just before the crash is present.

**Verify:** `cd host/EditRunKit && swift test --filter GuestCaptureProbe`. Check the runtime; each case should take well under 1 s.

## Chunk B: host parsing and presentation (EditRunKit, pure)
**Step B1: `ERK/Runtime/GuestCrashReport.swift`**
- `GuestCrashReport {kind: .signal(Int32, name) | .exception(name), reason, faultAddress?, frames: [String], logTail: String, logTruncated: Bool}`.
- `GuestCrashSummary` is Codable: `{kind, reason, frames: top 15}`.
- `GuestCaptureLocation.directory(container:runId:)` gives `Library/Logs/OnDeviceSwift/<runId>`. Both the stub and the reader use it.
- `GuestCrashParser.parse(crash: Data?, log: Data?) -> GuestCrashReport?`:
  - It never throws.
  - Unknown lines are skipped. A record without `end` is still used, and frames are capped.
  - With both an exception record and a SIGABRT record, the exception wins.
  - **The reason for SIGTRAP/SIGILL** is the last `Fatal error:` or `Precondition failed` line in the log, so Swift traps read as "Fatal error: Unexpectedly found nil…".
- `GuestLogTail.tail(_ data:) -> String`: the last 40 lines or 4 KB, whichever is smaller, cut on a UTF-8-safe boundary.
- Failing tests:
  - a signal record, an exception record, both together, a truncated record (no `end`), missing files (nil when both are missing; log-only otherwise), and garbage bytes;
  - tail limits: 41 lines, 4 KB in one line, multi-byte characters at the cut;
  - the Swift trap reason taken from the log.

**Step B2: presentation and records**
- `GuestLaunchRecord` gains `crash: GuestCrashSummary?`, read with `decodeIfPresent`.
- `LaunchStatus.exited` gets its reason from it.
- `GuestCrashPresentation`: `reasonLine` (for example "SIGSEGV at 0x0" or the exception reason) and `copyText` (the record, frames and log tail).
- Tests: an old `result.json` decodes with `crash == nil`; the reason line for each kind; `copyText` contains every section.

**Verify:** `swift test --filter 'GuestCrash|GuestLogTail|GuestLaunchRecord|LaunchStatus'`

## Chunk C: guest integration in LC (device-only path)
- **P-09 in `LCBootstrap.m`:**
  - After `:598`, if `userInfo[@"oswRunId"]` is present, call `osw_capture_install(<container>/Library/Logs/OnDeviceSwift/<runId>)`.
  - In `exceptionHandler` (`:742`), call `osw_capture_record_exception` before the existing `cancelRequestWithError:`, which keeps working.
- **P-09 in `AppSceneViewController.m`:** forward `oswRunId` into `userInfo`.
- **Host side:** `GuestRuntime.launch` takes a `runId` in its launch spec, and `LCRuntimeHost.m` passes it on. `GuestLauncher` generates a UUID per launch and keeps it in its session state.
- **Build setup:** `host/project.yml` adds the `GuestCapture` C sources to the LiveProcess target. Run `xcodegen generate`. Record P-09 in `PATCHES.md`.
- **Container cleanup:** the host prunes everything under `Library/Logs/OnDeviceSwift/` except the newest 5 launches.
- **Tests:** this is a TDD exception, because the vendored glue and the C core are already tested in A. Verify:
  - `scripts/vendor-lc.sh <clone> --check` passes, with P-09 listed;
  - the device-SDK build of the host and LiveProcess (the Stage 6 IPA build command), under `heavy` in the background.

## Chunk D: host exit path and stub scripting
**Step D1: `GuestLauncher.recordExit`** (`RT/GuestLauncher.swift ~359`)
- Every exit copies `output.log` into the run folder as `guest-output.txt`.
- For `crashed` and `launchFailed`, it runs `GuestCrashParser`, stores `record.crash`, and attaches the report to `lastExit`/`lastReport` for the notice.
- File input/output runs off the main actor. Errors are logged as `launch: crash-capture …` in `log.txt` and never reach the UI.

**Step D2: `GuestLauncher.watch(for: Duration) async -> GuestWatchEnd`**
- `GuestWatchEnd` is `.windowElapsed`, `.exited(GuestExit)` or `.hidden`.
- An exit continuation is resumed from `recordExit`. The timer uses the injected `sleep`.
- The pure classifier lives in `ERK/Agent/AgentAppCheck.swift`: `classify(launch: GuestLaunchRecord, end: GuestWatchEnd, stopRequestedByCheck: Bool) -> AgentAppRunOutcome` (`running`, `crashed`, `launchFailed`, `stoppedByUser` or `unavailable`).
- Failing tests (`AgentAppCheckTests`), covering each mapping:
  - certificate or extension missing → unavailable;
  - scene timeout → launchFailed;
  - exit with reason crashed → crashed;
  - user stop or hidden → stoppedByUser;
  - the check's own stop after the window → running.

**Step D3: `StubGuestRuntime`**
- It gains `script: [Int: StubLaunchScript]`, keyed by launch number. A script is `{output: [String], crash: .signal(Int32, frames) | .exception(reason) | nil, crashDelay: Duration}`.
- On the first scene the stub writes `output.log` and `crash.txt` in the real format to the same `GuestCaptureLocation` under the stub container. After `crashDelay` it calls `simulateCrash()`.
- This exercises the host read path in the simulator.

**Verify:** `swift test --filter AgentAppCheck`. The stub is covered by Chunk H.

## Chunk E: tool, runner, final check (EditRunKit; review with `review.concurrency`)
**Step E1: typed optional parameters and `ToolCall.run(seconds:)`**
- `Definition` parameters gain `type: .string | .integer` and `required: Bool`, defaulting to string and required, so existing tools don't change.
- `specs` emit the type and list only required parameters under `required`.
- The validator checks types per parameter, allows optional keys to be missing, and has an explicit `case "run"`. `seconds` defaults to 5 and is clamped to 2–10. A non-integer is an error.
- Failing tests (`ToolValidatorTests`):
  - the `run` spec has an integer `seconds` that is not required;
  - missing gives 5, 1 gives 2, 30 gives 10, "7" is an error;
  - the existing tools' specs are byte-identical to before.

**Step E2: runner**
- **Handler:** `public typealias AgentRunHandler = @MainActor (AgentAppRunRequest) async throws -> AgentAppRunReport`.
  - The request is `{seconds, isFinal}`.
  - The report is `{outcome, ranForMs, crash: GuestCrashSummary?, logTail, leftOpen: Bool}`.
  - It is injected through `AgentRunner.init(runApp:)`, `AgentChat.init`/`makeRunner`, and nil for `EvalRunner`.
- **`.run(seconds)` in `runTools`:**
  1. If `!(lastBuildSucceeded && !dirty)`, return the error "Build first: run needs a successful build of the current files."
  2. If `runs >= Caps.maxRuns (5)`, return the error "You've run the app 5 times in this request. Stop running and summarise."
  3. If the handler is nil, return outcome `unavailable` ("Running isn't available here").
  4. Otherwise set `phase = .runningApp`, call `onCheckpoint`, and await the handler. The whole handler duration goes into `runningSeconds`, which `wallTimeSeconds` excludes (the same pattern as `askingSeconds`).
  5. Increment `runs`, set `LoopState.lastRun`, append the log row `.ranApp(outcome, final: false)`, and append the result text from `AgentAppRunResultText`.
  6. If the handler throws `CancellationError`, return `.cancelled`. `closeThread` then writes "Not run".
- **`LoopState.lastRun`** (`AgentAppRunOutcome?`) is reset to nil by a successful build.
- **`Progress` gains** `runs`, `lastRun` and `runningSeconds`, decoded with `decodeIfPresent` so a thread saved mid-ask still loads.
- **Records:** `AgentRequestSummary` and `AgentRunRecord` gain `runs: [AgentAppRunSummary]?` with `{outcome, ranForMs, final}`.
- **Result text** (`AgentAppRunResultText`):

  ```
  outcome: <outcome>
  ranForMs: <n>
  reason: <reason>
  frames:
  …
  log (last 40 lines):
  …
  ```

  An empty log prints "(no output)".
- Failing tests (`AgentRunnerRunTests`, with `ScriptedBackend` and a fake handler and clock):
  - build first, both when nothing is built and when there is an edit after the build;
  - the 6th run gets the cap error and the handler is not called;
  - `run` in the same turn as `write_file` + `build` runs after them;
  - `ask_user` together with `run` gives the ask the existing alone-error, and the run still runs;
  - the result text for each outcome;
  - wall time excludes the handler's duration;
  - cancelling inside the handler gives `.cancelled`, a "Not run" result, and a thread that passes `AgentThreadCodec` round-trip.

**Step E3: final check in `finishOrNudge`**
- The runner exposes `endLaunch: .none | .needed | .leftOpen`, which the session reads. When `lastBuildSucceeded && !dirty`:

| Situation | What happens |
|---|---|
| Handler is nil, or the run cap is reached | `.succeeded`, `endLaunch = .needed` (today's behaviour) |
| `lastRun == nil` | Call the handler with `{5, isFinal: true}` and log `.ranApp(…, final: true)`. Then by outcome: **running** → `.succeeded(launched: true)`, `.leftOpen`. **crashed / launchFailed** → append a user text message, "Final check (you ended without running the app): <result text>. Fix the cause, rebuild, then run again.", and return nil so the loop continues within the turn cap. **stoppedByUser** → `.succeeded`, `.none`. **unavailable** → `.succeeded`, `.needed`, so the session surfaces the error as today. |
| `lastRun == .running` | `.succeeded`, `.needed` (one plain launch, because the check stopped the app) |
| `lastRun` is crashed or stoppedByUser | `.succeeded(launched: false)`, `.none` |

- Failing tests:
  - an auto-run when there was no run (the handler is called once with `isFinal`);
  - no auto-run after a healthy agent run, and `endLaunch == .needed`;
  - a final-check crash continues: request 2's last user message holds the crash text, and after a fix, rebuild and end there is a second final check that is healthy, with `.leftOpen`;
  - after a healthy final check, `endLaunch == .leftOpen`, so the session must not launch again;
  - a nil handler gives today's outcome.

**Step E4: prompt.** One line under "Tools:" for `run`, and a short "Running:" section with the spec's three bullets. Tests go in `AgentPromptTests`.

**Verify:** `swift test --filter 'AgentRunner|ToolValidator|AgentPrompt|AgentThreadCodec'`

## Chunk F: host handler and session (`review.concurrency`)
**Step F1: new `host/Sources/Agent/AgentAppCheckRunner.swift`, which implements `AgentRunHandler`**
1. Get the build from `AgentBuildAdapter.peekRequestBuild()`, a new non-consuming accessor. If there is none, return `unavailable`.
2. `ProjectBuildModel.launchForCheck(build:runDirectory:)` shares the body of `launch(build:)`: preflight, sign, then `GuestLauncher.launch`. It skips the ledger and `launchesAfterBuild` gates. The run folder is `<agent run folder>/app-run-<n>/`.
3. If the record is not `running`, classify it and return.
4. Otherwise `await launcher.watch(for: seconds)`. While the check is active, Back counts as stoppedByUser: the handler calls `launcher.stop()`. Stop already ends the guest.
5. At the end of the window, unless this is the final check and the app is healthy: set `stopRequestedByCheck`, call `launcher.stop()`, and await the exit with `TerminationWait`. The cover is dismissed through `isShowingGuest`.
6. For a healthy final check, mark the ledger consumed and return `leftOpen: true`.
7. Read the log tail and crash from the run folder that D1 wrote.
8. The whole body is wrapped in `withTaskCancellationHandler`. Cancelling calls `launcher.stop()` and throws `CancellationError`.

**Step F2: `AgentChatSession`**
- Inject the handler.
- Replace `launches = outcomeSummary?.launches` with the runner's `endLaunch`. Call `launchBuild()` only for `.needed`, which fixes the double launch.
- `writeProgress` writes the phase "running app".
- The editor stays locked as it is now.
- The idle timer stays disabled during a run.

**Verify:** a host build plus Chunk H. The session wiring is glue (a TDD exception); `endLaunch` behaviour is covered in E3.

## Chunk G: crash notice and the Show log sheet (UI styling is a TDD exception)
- `PipelineNoticeView` (`:54-66`) and `AppsHomeView` (`:122-129`): for a crash, the notice shows `reasonLine` and a **Show log** button.
- New `host/Sources/UI/GuestCrashLogSheet.swift`:
  - sections for the record, the frames and the log tail, in a monospaced, selectable font;
  - a **Copy** button (`UIPasteboard`, `copyText`);
  - "No output captured" when the log is empty.
- `-ui-demo crash-notice` and `crash-log` scenes, plus `scripts/sim-crash-screens.sh`, write `work/dist/screens/crash-{notice,log}-{light,dark}.png`.
- **Verify:** `cd host && xcodegen generate`, then `heavy scripts/sim-crash-screens.sh` in the background. Post the 4 screenshots with `leo_chat_post`.

## Chunk H: simulator e2e (`-agent-chat-e2e`, verdicts written test-first)
**Request 0's script:** write a file that crashes, build, then `run`. Stub launch 1 has output `["booting", "Fatal error: Unexpectedly found nil…"]` and a SIGTRAP after 300 ms. Then write the fix, build, and `end_turn`. The final check uses stub launch 2, which is healthy.

**Request 1** keeps the existing ask, kill and resume flow and ends with a healthy final check after the resume.

**`AgentChatE2EVerdict` (`:111-119`) is rewritten:**
- Request 0 has 2 launches before its end: the run and the final check.
- The run's `tool_result` contains `crashed`, the Fatal error reason and `booting`.
- The run folder has `guest-output.txt`, and `result.json` has `launch.crash`.
- After each successful request, the app is open (`runningProjectID` and `isShowingGuest`), with no post-request launch.
- `runs` is present in the summaries.

**`AgentE2EVerdict` (`:47-53`, one-shot):** expect 1 launch, the final check, and 0 post-request launches.

**Verify:** `swift test --filter 'AgentChatE2EVerdict|AgentE2EVerdict'`, then `heavy scripts/sim-agent-chat-e2e.sh` and `heavy scripts/sim-agent-e2e.sh`, in the background, giving `PASS`. Post the e2e JSON.

## Chunk I: live smoke, device handoff, docs/history/RESULTS.md
- `agent-live-verdict.py` adds `ran=yes/no final_check=yes/no` and the cost. These are reported, not gated, and `launch_problems` is unchanged.
- **One Haiku run, with approval first** (per the spend memory):
  `AGENT_API_KEY="$ANTHROPIC_API_KEY" scripts/sim-agent-live.sh "make me a habit tracker" claude-haiku-5-5`
- Device IPA through Drive (the Stage 6 handoff). Evan runs the two spec scenarios and shares the runs.
- docs/history/RESULTS.md: the capture verdict for a signal, a Swift trap and an NSException; the agent fix rate; the cost.

## Order, dispatch and review
- **Parallel first wave:** A, B and E.
- **Then:** C after A; D after B; F after D and E; G after B and D; H after F; I after H.
- **Effort:**
  - A, E and F: `implement`, high. A is signal-safety; E and F are concurrency and cancellation.
  - B, D and G: medium.
  - C: medium.
  - H: medium.
  - I: low.
- **Reviews** (bar: fix P0/P1 and anything a real user can hit; record the rest as accepted risks):
  - A+C → `review`, with the signal-safety checklist stated in the prompt;
  - B+D+G → `review`;
  - E+F → `review.concurrency`;
  - H+I → `review`.
- Run the full `swift test` and both sim e2e scripts once, at the merge gate, under `heavy`.

## Risks and open questions
1. **What "launched once more only if dismissed" means.** The plan reads it as: a healthy agent `run` always stops the app, so the request ends with one plain launch (`.needed`) and no second check. The alternative is to leave the app open whenever the agent's last run was healthy, but the runner can't know a run is the last one. **Needs a decision.**
2. **Ending with a known crash.** The agent can end after a crashed `run` without changing anything. The plan treats this as `.succeeded(launched: false)` with no launch, and the summary shows the crash. The other option is a distinct outcome or a forced continue. **Needs a decision.**
3. **The final check ignores `launchesAfterBuild`.** A user who turned auto-launch off still sees the check. The plan's lean is to always check and leave the app open when healthy. The alternative is to stop and dismiss when the setting is off. **Needs a decision.**
4. **NSLog on device.** The spec says NSLog reaches stderr, but on iOS NSLog goes to os_log unless `OS_ACTIVITY_DT_MODE` is set. Setting that variable before the guest's `main` also mirrors the system's os_log noise, which the 1 MB cap bounds. Recommendation: leave it off, check NSLog in the device test, and turn it on only if it's missing.
5. **SIGTRAP and JIT.** If LC's JIT or debugger mode uses traps, a SIGTRAP handler could intercept them. Mach exception ports normally take precedence over signals, but this is unverified on device. If it shows up, the fallback is to drop SIGTRAP; Swift traps on arm64 mostly arrive as SIGTRAP, so coverage would suffer.
6. **Signal-safety caveat.** `backtrace` and `backtrace_symbols_fd` are not formally async-signal-safe on Darwin. They are warmed at install and widely used. Bytes still in the pipe when the process dies are drained best-effort.
7. **Wall-time exclusion covers the whole handler** (launch plus window), not just the watch window. The launch part is bounded by the 15 s first-scene timeout.
8. **Shared containers.** Only private-container guests get the security-scoped bookmark, so a shared-container guest would capture nothing. All agent-built apps are believed to be private; this is unverified.
9. **The guest code runs only on device.** The C core is tested on macOS (Chunk A), but the LC glue is checked only by Evan's device test.
10. **Cost of the probe target.** It adds an executable target and a C target to EditRunKit. The alternative is no automated test of the signal path at all.

## Orchestrator resolutions (2026-12-04)
1. Risk 1: accepted as written. A healthy agent `run` always stops the app; the request ends with one plain launch (`.needed`). That is the spec's "launched once more at the end only if that run was dismissed".
2. Risk 2: if the request ends while `lastRun` is crashed or launchFailed and nothing was built since, nudge once with the same continue path as a final-check crash ("The app crashed on your last run and you haven't fixed it: …"). If the agent then ends again, finish with `.succeeded(launched: false)` and no launch. Add a test for each step.
3. Risk 3: the final check always runs. If `launchesAfterBuild` is off, a healthy final check is stopped and dismissed (`endLaunch = .none`), not left open. Add a test.
4. Risk 4: as recommended. `OS_ACTIVITY_DT_MODE` stays off, and the device test checks whether NSLog appears.
5. Risks 5, 6, 8, 9: accepted. The device test covers them: SIGTRAP coexisting with JIT, and private containers. Record what the device test finds in docs/history/RESULTS.md.
6. Risk 10: accepted. The probe target stays.

## Accepted risks

Found in review of the implementation and not fixed: each needs a contrived coincidence or only degrades a diagnostic.

- **Process-wide re-entrancy guard.** `g_in_handler` is one flag for the process. A second fatal signal on another thread while the first is being recorded skips its record and goes straight to default handling; the first record is written.
- **Half-failed install.** If `osw_capture_install` fails after `dup2` of fd 1 or 2, those descriptors are not restored. Output then goes to a pipe nobody reads, which only happens when the guest's own container is unwritable.
- **`sigaltstack` on the main thread only.** A stack overflow or fault on another thread runs the handler on that thread's stack; a stack overflow there can lose the record. The main thread, where SwiftUI work runs, is covered.
- **`dladdr` loader lock.** `backtrace_symbols_fd` can take the loader lock inside a signal handler; if the fault happened while another thread held it, the handler can hang until the host's timeout stops the guest. The record's header and signal lines are written first.
- **Output after the cap is dropped.** Past 1 MB, output is discarded until exit; the marker says so. A crash after the cap keeps its crash record but not its last output lines.
- **Non-atomic cap reservation.** The reader thread and the crash handler reserve log bytes with a plain add, so the cap can be exceeded by a few KB in a race.
- **Drain race.** The handler drains the pipe once before writing; bytes written by another thread after that drain can be missing from the log tail.
- **Parsing on the main actor.** The launcher reads and parses `crash.txt` and `output.log` on the main actor. Both are capped (1 MB log, 64 frames), so the cost is a few milliseconds.
- **`logTruncated` marker check.** The parser looks for the truncation marker text anywhere in the log, so a guest that prints that exact line shows as truncated.
- **`applyCapture` snapshot.** The launcher applies the capture it read at exit; output the guest flushes between that read and process death is not in the report.
- **Container path on device.** The guest's data container is derived as `<installRoot>/Data/Application/<dataUUID>`. The simulator's stub writes there; on a real device this needs a check at the first device run (batch device testing).
