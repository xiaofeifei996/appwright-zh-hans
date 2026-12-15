# Agent keeps working in the background, with a Live Activity

Owner: Evan. Created 2026-12-04. Builds on agent questions and crash monitoring
(`docs/specs/2026-12-04-crash-monitoring.md`). It is implemented after crash monitoring merges.

## Goal
An agent request keeps running after the user leaves OnDeviceSwift: its API calls, file edits and builds.
A Live Activity shows its progress, and a notification fires when the agent needs the user.

## Decisions (Evan, 2026-12-04)
- **Background is for the agent.** Guest apps don't get background or Live Activity support from this
  change.
- **Pause for crash checks.** A `run` (or the final check) can't show the app in the background. The
  request pauses, with the Live Activity saying "Ready to test", until the user returns. The check then
  runs and the request continues.
- **A Live Activity plus a notification when the agent needs you.** The Live Activity shows progress. A
  local notification fires only for these moments: a question, ready to test, done, failed. It never fires
  for progress.

## Design
1. **Background execution: `BGContinuedProcessingTask` (iOS 26).**
   - **Submit:** when a request starts, which is in the foreground because the user taps Send, the host
     submits a continued-processing request.
     - Its identifier is `<bundle id>.agent.<project id>.<submission n>`, registered right before each submit, under a wildcard in
       `BGTaskSchedulerPermittedIdentifiers`.
     - Its title is the project name and its subtitle is the current phase.
     - If the system refuses it, the request still runs while the app is foreground, as today, and the log
       notes "Background not available".
   - **While the request runs:**
     - Progress is reported continuously, as the API requires, so the system doesn't expire the task. The
       task's `progress` uses turns used out of the turn cap, and becomes indeterminate during builds.
     - The title and subtitle are updated on each phase change.
   - **Expiry or the user stopping it:** both are treated exactly like Cancel. The thread is checkpointed,
     open tool calls are closed as "Not run", and the request is marked "stopped in background".
   - **Ending the task:** it completes when the request finishes, fails or pauses (see 3), with success
     set to whether the request succeeded.
   - **Builds in the background:** the in-process compiler runs as normal. If a build fails only because of
     the background (for example, memory pressure kills it), it surfaces as a normal build failure. It is
     not retried silently. A jetsam kill of the whole app during a background build closes the request
     as cancelled on the next launch.
2. **Live Activity** (a new widget extension, `OnDeviceSwiftActivity`, ActivityKit).
   - **Attributes:** project name and icon (symbol and tint).
   - **Content state:** a phase (`thinking`, `editing`, `building`, `asking`, `readyToTest`, `done`,
     `failed`, `stopped`), turns used out of the cap, the last build result, and one short line (for
     example, "Building… 2 errors fixed").
   - **Lifetime:** it starts with the request. It is updated locally from the app on phase changes, with
     coalesced updates of at least 1 s apart. It ends on done, failed or stopped, staying 15 min on the lock
     screen, then dismissed.
   - **Layouts:** lock screen, Dynamic Island (compact, minimal, expanded). Tapping it deep-links to the
     project's agent sheet.
   - **If disabled:** if Live Activities are disabled or the start fails, everything else still works.
3. **Pausing for the user.** `ask_user` and `run` (or the final check) need the foreground.
   - **Foreground:** behaviour is unchanged.
   - **Background:** the request pauses. The thread is checkpointed as it already is for asks, the
     continued-processing task completes, and the Live Activity moves to `asking` or `readyToTest`.
   - **On return:** when the user opens the app (via the notification, the Live Activity, or by hand), the
     agent sheet opens on that project.
     - For a question, the cards show.
     - For a run, the check starts automatically once the sheet is visible.
     - The request then continues in the foreground. If the user leaves again, a new continued-processing
       task is submitted on resume.
   - **No double counting:** a paused request keeps its request index and its cap counters. Time spent
     paused counts toward neither wall time nor turns.
4. **Notifications** (`UNUserNotificationCenter`, local).
   - **Permission:** asked once, the first time the user sends an agent request.
   - **When they fire:** only while the app is in the background, for a question ("<Project> has a
     question"), ready to test, done (with the agent's one-line summary) and failed. The thread
     identifier is the project id. Tapping a notification deep-links like the Live Activity.
   - **If denied:** the Live Activity still works.
5. **Signing and SideStore.**
   - The widget extension needs one more App ID, for three in total.
   - The README and device checklist note that SideStore must keep extensions, as it already must for
     LiveProcess.
   - The IPA build script includes the extension, and the app's Info.plist gains `NSSupportsLiveActivities`
     and the BG task identifiers.

## Out of scope
- Starting or resuming agent requests while the app isn't running, which would need push or server-side
  infrastructure.
- Answering questions from the notification or the Live Activity directly. Tapping opens the app.
- Background or Live Activity support for guest apps.
- A queue of multiple projects' requests running at once. One request at a time, as today.

## Verification
- **Phase 0 (device spike, Evan):** this must pass before the full build.
  - A build with a continued-processing task and a minimal Live Activity.
  - Start a long scripted request (a scripted backend with a few real builds, with no API spend), leave the
    app, and lock the phone.
  - Check that the builds complete in the background, the Live Activity updates, and the task survives at
    least 2 minutes.
  - Also check that SideStore installs the widget extension.
  - **NO-GO path:** if continued processing is refused or killed early, fall back to `beginBackgroundTask`
    (about 30 s). The Live Activity then says "Paused, open to continue". Evan decides.
- **Unit tests (EditRunKit):**
  - the phase-to-content-state mapping and update coalescing;
  - pause and resume for ask and run in the background, keeping the request index, counters and wall time;
  - expiry is handled as cancel, leaving a valid thread;
  - the notification decision table: background only, the four events;
  - a refused task submission falls back to foreground-only.
  - The background scheduler, ActivityKit and notifications are injected behind protocols.
- **Simulator:**
  - Extend `-agent-chat-e2e` with a scripted background flag: background during a request, pause on an
    ask, resume, pause on a run, resume, done.
  - The verdict checks the recorded phase transitions and the notification events.
  - Screenshots of the Live Activity layouts, from previews, in light and dark.
- **Device (Evan):**
  - Send a vague app idea and leave the app.
  - Answer the question from the notification.
  - Leave again.
  - Get "Ready to test" and return.
  - The request finishes while you are away.
  - Share all runs.
- **Done:** a docs/history/RESULTS.md section covering the Phase 0 verdict, background build timings against
  foreground, the device verdict, and any expiries.
