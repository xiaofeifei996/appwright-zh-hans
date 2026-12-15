# The agent sees the running app

Owner: Evan. Created 2026-12-06. This came out of the gap review: after `run`, the agent is blind except for 2–10 s of logs and crash info. Evan approved "SDK quick fixes, then the screenshot tool."

## Goal
After running the app, the agent can look at what it built. It sees an image of the screen and a short list of the on-screen elements, so it can catch layout, color, truncation and empty-state mistakes before telling you it's done.

## Today
- `run(seconds)` launches the guest for 2–10 s and returns a health verdict, the stdout/stderr tail, and any crash reason. Output comes back through files the guest writes into `<container>/Library/Logs/Appwright/<runId>/` (`GuestCapture.c`, `AgentAppCheckRunner`).
- The guest UI is composited out of process (scene hosting), so the host can't reliably capture its pixels.
- s21 built the image path: `ImageFit` (≤1568 px long edge, ≤1.15 MP), `ImageIOReencoder`, image `tool_result`s, and stubbing of old images in the history.

## Design
1. **`run` gains `screenshot: true|false`**, default false.
   - When true, the result adds an image of the app's screen taken about 0.5 s before the run window ends, plus an element summary.
   - It is opt-in because each image costs about 1.5k tokens.
2. **Capture inside the guest.** This is a new LiveContainer patch, P-10.
   - The host passes `oswShotAtMs` in the launch request's `userInfo`, next to `oswRunId`.
   - At that time, the guest's bootstrap draws its key window with `drawHierarchy(in:afterScreenUpdates: true)` and writes `shot.png` into the run's capture folder.
   - It also walks the view tree and writes `tree.txt`. Each line holds an element's type, its accessibility label or text, its frame, and whether it's a control. The file is capped at 4 KB.
   - Nothing is captured if the app crashed, or exited before the capture time.
3. **Result.** The `run` tool_result gets three parts:
   - the existing text;
   - `Screen (393×852 pt):` followed by the element summary;
   - the image, fitted through `ImageFit` and sent as JPEG.

   Fallbacks:
   - If the PNG is missing, the text says "No screenshot: the app exited before the capture time."
   - If the image is blank (all one color), the text says "Screenshot came back blank." and no image is sent. The agent must not guess at what the screen shows.
4. **History.** Screenshots from earlier requests in the API copy become `[Screenshot from an earlier run; run again with screenshot: true to see the current screen.]`. Screenshots in the current request are kept, but at most the last 3 stay in the API copy. Older ones within the request are stubbed the same way, because each build makes them stale.
5. **Prompt.**
   - After building or changing UI, run with `screenshot: true` once and check the result against the request: layout, text cut off, contrast, dark mode, empty states.
   - Don't take a screenshot on every run.
   - The screenshot shows the launch screen state only. You can't tap or scroll.
6. **Feed.** The run row shows a small thumbnail of what the agent saw, and tapping it opens the image full size. agent.json gains `screenshots: [{runId, bytes, blank}]`. Files stay in the run's records folder.
7. **Limits:** at most 6 screenshots per request, and the 7th gets the cap message. Capture adds no time to the run.

## Out of scope
- Tapping, scrolling or driving the UI.
- Capturing more than once per run.
- Video.
- Host-side capture.
- Capturing `os_log`.
- Screenshots of other apps or the system UI.

## Verification
- **Unit tests:**
  - result building with an image, a missing PNG, a blank image and the tree cap;
  - blank detection;
  - history stubbing: earlier requests are stubbed, and only the last 3 are kept within a request;
  - the cap;
  - agent.json fields;
  - the prompt line.
- **Simulator:**
  - the stub guest writes a fixed `shot.png` and `tree.txt` into the capture folder;
  - the scripted agent e2e calls `run(screenshot: true)` and asserts that the tool_result sent to the backend holds one image block plus the tree text;
  - a `-ui-demo` scene for the feed thumbnail, in light, dark and AX5.
- **Device (Evan), the main uncertainty.** Ask for any app. In the feed, check that the screenshot thumbnail shows the real app rather than a blank frame, and that the agent mentions what it saw. If the image is blank on the device, the fallback text applies and we revisit the capture method.
