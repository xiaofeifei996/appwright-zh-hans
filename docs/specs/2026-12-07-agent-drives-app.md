# The agent drives the running app, with longer runs and logs

Owner: Evan. Created 2026-12-07. From the gap review, Evan picked "1 UI driving" and "2 Longer runs + logs".

## Today (explore pass)
- `run(seconds 2–10, screenshot?)` launches the guest. It returns health, crash info, the stdout/stderr tail, and optionally one launch-time screenshot plus `tree.txt` (P-10 `GuestShot`).
- The agent can't tap, scroll or see past the launch screen.
- In s23 the screenshot button added a host→guest request channel: a Darwin notification `osw.shot.<runId>`, plus a `req-<token>` file watched with a vnode source, answered with `req-<token>.png`.
- Logger/os_log output, hangs and memory are not captured (`GuestCapture.c` pipes stdout/stderr only).

## Design
1. **Tool shape.** `run` gains two parameters.
   - `steps: [Step]`, at most 8 per call.
   - `seconds`, now 2–30 (default 5). It is the time the app runs before the steps start; the steps get their own budget (below).

   `Step` is one of:
   - `{op:"tap", id, label}`
   - `{op:"scroll", id?, dir:"up"|"down"}`
   - `{op:"type", id, text, clear?}`
   - `{op:"back"}`
   - `{op:"wait", ms ≤ 2000}`
   - `{op:"shot"}` (capture now)
2. **Element ids.** Each line in the element list gets an index id: `[12] Button "Add" (20,700 353×44)`. A step names the `id` and the `label` it expects. If the label at that index no longer matches, the guest falls back to a unique label match; if there is none, it answers `stale` and taps nothing. Ids are only valid against the most recent list the agent saw.
3. **Guest actions (P-11).** These run on the guest's main thread, in-process, with no private touch synthesis.
   - **tap:** `accessibilityActivate`. If that fails, a UIControl gets `sendActions(.touchUpInside)`, and a UISwitch is toggled and gets `.valueChanged`.
   - **scroll:** the nearest UIScrollView's content offset moves by 80% of the view's height, with `accessibilityScroll` as the fallback.
   - **type:** `becomeFirstResponder`, then `insertText`. With `clear`, select all and delete first.
   - **back:** `accessibilityPerformEscape`. The fallbacks are popping the top UINavigationController, then dismissing the presented controller.
   - **settle:** after each action the guest waits until the element tree stops changing, for at most 500 ms.
   - The element walk also covers presented windows, so alerts and sheets are included.
4. **Channel.** The host writes `req-<token>.act` (JSON steps) through ConfinedFile and posts the existing trigger.
   - The guest answers each step in place as `req-<token>-<i>.json`: `{status: ok|stale|notFound|noEffect, tree}`. Shots are written as `req-<token>-<i>.png`, last.
   - The host waits up to 2.5 s per step, and 25 s of step time in total per call.
5. **Result.** Per step: the status plus the element list (each list capped at 4 KB, as today).
   - Images are sent for `shot` steps and for the final state. At most 3 images per `run` call. The existing per-request screenshot cap rises from 6 to 12, and the history stubbing from s22 is unchanged.
6. **Logs, hangs, memory (P-11).** The guest writes all three next to `output.log`, and the run result adds a `Logs:` tail of at most 40 lines / 2 KB plus counts.
   - Logger/os_log entries come from `OSLogStore(scope: .currentProcessIdentifier)`, polled every 0.5 s.
   - A main-thread watchdog (ping every 250 ms) records a hang of 2 s or more, with a main-thread backtrace.
   - Peak `phys_footprint` is reported as a delta from launch.
7. **Prompt.**
   - After building UI, check the main flow: tap through it with `steps`, then check the screens against the request.
   - Use labels from the latest element list. Give important controls accessibility labels, which helps VoiceOver too.
   - The agent can't drag, pinch, long-press, use system permission alerts, share sheets or photo pickers, or press the keyboard's own keys (text is inserted directly instead).
   - If a step comes back `stale`, re-read the list rather than guessing.
8. **Feed.** The run row shows "Tapped Add", "Scrolled down" and so on as sub-lines, plus the thumbnails, and "Hang 2.4 s" or "Peak 180 MB" when relevant.
9. **User-visible:** the "Claude is checking your app" banner from s16 stays up for the whole run, including the steps, and touch blocking stays on.

## Out of scope
- Gestures beyond tap and scroll.
- System UI.
- Touch synthesis: revisit only if accessibility activation fails on a device.
- A persistent interaction session across tool calls.
- Video.
- Self-tests.

## Verification
- **Unit tests:**
  - step validation and caps;
  - id/label staleness resolution, with a fixture tree;
  - result assembly (statuses, image cap, log tail cap);
  - the per-step timeout, with an injected clock;
  - the prompt lines;
  - feed sub-line text.
- **Simulator:**
  - The stub guest gains a real UIKit/SwiftUI fixture app: a list, a NavigationLink to a detail, a TextField, a Toggle and an alert.
  - A scripted agent e2e runs tap → detail → back → type → toggle → alert, then asserts the statuses, the tree changes and the images.
  - A Logger line and a forced 3 s main-thread sleep appear in the result.
  - `-ui-demo` feed rows in light, dark and AX5.
- **Device (Evan):**
  - Ask for "a to-do app with a detail screen". The feed should show the agent tapping into a detail and back.
  - Check `OSLogStore` returns entries inside LiveProcess.
  - Check List rows and NavigationLinks activate.
