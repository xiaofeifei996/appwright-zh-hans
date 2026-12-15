# Agent check indicator: "hands off" while the agent runs your app, "done" when it hands back

Owner: Evan. Created 2026-12-05.

## Goal
When the agent opens the user's app to check it, the user can tell it is the agent driving and knows to leave it alone. When the check ends, it is obvious that the agent has finished and whether the app was left open for the user.

## Today
- The agent's `run` tool (2–10 s, default 5) and the final check (5 s) launch the guest through the same full-screen cover as a user Run (`GuestPresentation.swift`, `GuestSceneCover`).
- The check is passive: the agent watches for exit or crash, then collects logs. It never taps the app or takes screenshots.
- Nothing marks the cover as agent-driven. Back, Stop and Rebuild stay live, and tapping Back ends the check early.
- After a healthy final check the app is left open with no handover signal. A failed check closes the cover silently.

## Design
1. **Agent check state.** `GuestLauncher` gains an observable `agentCheck: AgentCheckPresentation?` holding the start time, the seconds and `isFinal`. `AgentAppCheckRunner` sets it before launching and clears it when the watch ends. Every exit path clears it: timer, exit, crash, user stop, error.
2. **While checking** (drawn in `GuestSceneCover`, above the guest):
   - **Banner:** a glass banner at the top replaces the capsule. It reads "Claude is checking your app" with a sparkles symbol, a ring counting down the seconds and a "Don't touch" subline.
   - **Scrim:** a transparent scrim blocks touches on the guest, so the user can't knock the check off course. Under it, the guest is dimmed slightly, about 15%, so the state reads at a glance.
   - **Escape hatch:** the banner has one button, **Stop Check**. It ends the check early, the same as Back does today, and the agent is told the user stopped it. Back, Stop and Rebuild are hidden until the check ends.
   - **Accessibility:** VoiceOver announces "Claude is checking your app. Please wait."
3. **When the check ends:**
   - **App left open** (healthy final check): the banner changes to "Done: your app is ready" with a checkmark and a success haptic, then fades after 2 s. The scrim lifts and the normal capsule returns. The app is now the user's.
   - **App closed** (a mid-run check, or a failed or crashed check): the cover closes as it does today. The chat shows a one-line toast at the top of the sheet: "Check finished" or "Check found a problem". The log row stays.
   - **User stopped it:** the cover closes. The chat logs "You stopped the check", and the agent gets that as the run result, so it doesn't retry blindly.
4. **Unchanged:**
   - user-initiated Run (no banner, no scrim);
   - the Live Activity ("Testing the app…");
   - background behavior (a check only starts with the app in the foreground).

## Out of scope
- The agent tapping or screenshotting the app.
- Changing check durations.

## Verification
- **Unit tests (EditRunKit or a testable host type):**
  - `agentCheck` is set for agent runs and nil for user runs.
  - It is cleared on every exit path.
  - Stop Check reports a user stop to the agent.
- **Simulator:** `-ui-demo` scenes for checking (light, dark, AX5), done-left-open, and the closed toast. The scripted agent e2e asserts that the banner state appears during the final check and clears afterwards.
- **Device (Evan):** ask the agent for an app and watch the check. Is the banner clear, and does the handover feel obvious?
