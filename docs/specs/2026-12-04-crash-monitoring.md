# Crash monitoring and the agent `run` tool

Owner: Evan. Created 2026-12-04. Builds on Stage 6 (embedded runtime) and agent questions
(`docs/specs/2026-12-04-agent-questions.md`).

## Goal
When a guest app crashes, capture why: the signal or exception, a backtrace, and its recent output.
Give the agent a tool that runs the app and reports that back, so it can fix launch crashes itself.

## Today
- The host only learns that the extension went away. It has no exit status, signal, log or backtrace.
  The one exception is an uncaught NSException, which LC reports with its reason.
- Guest stdout, stderr and os_log are not captured anywhere.
- The agent's `build` tool returns compile diagnostics only. The app is launched once, after the agent
  has finished, so the agent never sees a launch outcome.

## Decisions (Evan, 2026-12-04)
- **Spec this before HIG access.**
- **Visible check.** When the agent runs the app, it opens full-screen over the agent sheet for the check,
  then closes back to the chat.
- **The agent decides when to run, plus a final check.** It has a `run` tool, and it always runs once after
  its last successful build, before it says it's done.

## Design
1. **Capture in the guest** (LiveProcess or guest bootstrap, before the guest's `main`).
   - **Output:** redirect fd 1 and 2 to a per-launch log file that the host can read. The planner picks
     the location: the guest data container or the app group.
     - The file is capped at 1 MB; past that, writing stops and a truncation marker is added.
     - Swift `print`, `fatalError` and precondition messages, and NSLog, all reach stderr or stdout.
     - os_log is out of scope.
   - **Fatal signals:** a `sigaction` handler for SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT and SIGFPE.
     - It writes a crash record to a sibling file: the signal, the fault address, and up to 64 frames via
       `backtrace_symbols_fd`.
     - It then restores the default action and re-raises, so the process still dies normally.
     - Swift traps arrive as SIGTRAP or SIGILL, so they are covered.
   - **Uncaught NSException:** its reason and call stack go into the same crash record. LC's existing
     handler keeps working.
2. **Host reads it** (EditRunKit). A `GuestCrashReport {signal|exception, reason, frames, logTail}` is
   parsed from those files whenever a launch ends in `crashed` or `launchFailed`.
   - The log tail is the last 40 lines or 4 KB, whichever is smaller.
   - Missing or corrupt files give a report with only what is known. Parsing never throws to the UI.
   - The run record gains `launch.crash` (signal or exception, reason, the top 15 frames) and keeps a copy
     of the full log as `guest-output.txt`.
3. **Agent tool `run(seconds?)`.** `seconds` defaults to 5 and is clamped to 2–10.
   - **Precondition:** the current files must be built successfully with no edits since the build. If not,
     it returns an error result: "Build first".
   - **Behaviour:** it presents the guest cover over the agent sheet, launches through the normal
     `GuestLauncher` path with the same preflight, waits for the first scene, then watches for `seconds`.
   - **Result**, as a short text block:
     - the outcome: `running` (healthy for the whole window), `crashed`, `launch_failed`, `stopped_by_user`
       or `unavailable` (for example, no certificate);
     - `ranForMs`;
     - for a crash, the reason and the top 15 frames;
     - the log tail.
   - **After the check:** the guest is stopped and the cover dismissed, back to the chat. The exception is
     the final check, below.
   - **User or cancel:** if the user taps Back or Stop during the check, the outcome is `stopped_by_user`.
     Cancelling the agent while it runs stops the guest and closes the tool call as "Not run".
   - **Caps:** a run counts as a tool call. Its watch window is excluded from the agent's wall-time cap,
     like waiting on a question. At most 5 runs per request; a 6th returns an error saying "stop running
     and summarise".
   - Allowed in the same turn as other tools, except `ask_user`.
4. **Final check.** If the agent ends a request after a successful build without a `run` since then, the
   runner performs one `run` itself.
   - **Healthy:** the app stays open, as the existing post-request launch does today. That launch is
     removed, so the app is never launched twice.
   - **Crashed:** the result goes back to the agent as a tool-style message and the request continues,
     within the existing caps.
   - A healthy agent-initiated `run` after the last build also counts as the final check. The app is
     launched once more at the end only if that run was dismissed.
5. **System prompt.** One short section:
   - Run the app after meaningful changes, especially to app launch, state or persistence.
   - Read crash reports and logs, fix the cause, rebuild and run again.
   - `print` is visible to you through `run`, so add temporary logging when diagnosing.
6. **UI for the user.** The crash notice (editor and Apps home) shows the reason line and a **Show log**
   button. It opens a sheet with the crash record, the frames and the log tail, plus a Copy button.

## Out of scope
- Watching a running app beyond the check window, or catching crashes that need user interaction. Those
  are reported by the user, and the notice now carries the reason.
- Symbolicating frames beyond `backtrace_symbols_fd`, os_log capture, and memory or hang (watchdog)
  diagnosis.
- The agent tapping or driving the UI.

## Verification
- **Unit tests (EditRunKit):**
  - crash record and log parsing, including truncated, missing and corrupt files;
  - log tail limits;
  - `run` validation: build first, seconds clamp, the 6th-run error;
  - the result text for each outcome;
  - the final-check rules: an auto-run when missing, none after a healthy run, crash feedback continuing
    the request, and no double launch;
  - cancel during a run leaves a valid thread.
- **Simulator:**
  - `StubGuestRuntime` gains scripted crash and log output.
  - Extend `-agent-chat-e2e`: build, run, a scripted crash, a fix, a rebuild, a healthy final check, and
    the app staying open.
  - Screenshots of the crash notice and the Show log sheet, light and dark.
  - The guest-side capture can't run on the simulator; see Device.
- **Live:** one Haiku smoke on the simulator to check that the agent calls `run` or gets a final check,
  within the $5 budget.
- **Device (Evan):**
  - Ask the agent for an app, then a follow-up that introduces a crash on launch (for example, force-unwrap
    a missing value). Check that the agent sees the reason and fixes it.
  - Separately, crash an app by hand, after its launch check, and check that the notice shows the reason
    and that Show log has output.
  - Share all runs.
- **Done:** a docs/history/RESULTS.md section covering the crash capture verdict (signal, Swift trap, NSException), the
  agent fix rate on the device test, and the cost.
