# Send a screenshot of the running app to the agent

Owner: Evan. Created 2026-12-06. Evan asked to let users send the agent a screenshot from testing, for fixes. He then simplified it: "why dont we just add a custom screenshot button to the run/stop bar at the top?"

## Goal
While trying a built app, you tap a camera button in the run bar. Appwright captures the app's screen, takes you to the project's agent chat with that image already attached, and you type what's wrong.

## Today (explore pass)
- The guest runs in the LiveProcess extension, and its scene is hosted inside Appwright's window. `GuestCapsule` (`GuestPresentation.swift`) is the host overlay with Back to editor, Stop and Rebuild.
- Host-side capture of the hosted scene is unreliable, because it is out-of-process content. The guest can capture itself: P-10 `GuestShot` uses drawHierarchy on its key window and writes `shot.png` atomically into `<container>/Library/Logs/Appwright/<runId>/`. Today that is one-shot, scheduled at launch through `oswShotAtMs`.
- There is no host→guest channel after launch. The only shared place is the capture folder.
- s21 attachments live in `<project>/Attachments/`, and the s22 hardening reads guest files through `ConfinedFile` and `ScreenshotProcessor`.

## Design
1. **Button.** `GuestCapsule` gains a camera button, "Screenshot for agent", with a VoiceOver label. It sits next to Stop and Rebuild. It is disabled while a capture is in flight. When the app has exited, the button is hidden.
2. **On-demand capture (P-10 extension).**
   - The guest gets a repeatable `osw_shot_now`, which writes `req-<n>.png` into its capture folder.
   - The host asks for a capture through a trigger the guest watches. The plan picks the mechanism, in this order of preference:
     1. a Darwin notification named per run (`osw.shot.<runId>`), if it crosses the host-to-extension sandbox;
     2. otherwise a request file in the capture folder, which the guest watches with a dispatch source.
   - Capture runs on the guest's main thread with the s22 limits: a finite size and a ≤12 MP render.
3. **Read-back.**
   - The host waits up to 1.5 s for `req-<n>.png`. It reads the file through `ConfinedFile` and validates it with `ScreenshotProcessor` (pixel budget and blank detection).
   - If the capture times out or comes back blank, the user sees "Couldn't capture the app's screen." in the capsule, and nothing opens.
4. **Hand-off.**
   - On success, the guest keeps running in the background exactly as Back to editor leaves it.
   - Appwright opens the project's agent chat with the image added to the composer as an attachment chip named `Screenshot.png`, sanitized and de-duplicated, using the s21 path, and focuses the text field. Nothing is sent until you tap Send.
   - If the agent is running, the chip still goes into the draft, and you can send when it finishes, the same as attaching today.
   - Chats from before s21, which have no attachments, open a new chat instead, with the chip in it.
5. **Records:** the image is an ordinary attachment, so s21's agent.json and feed handling covers it. No new log kinds.

## Out of scope
- Detecting system screenshots.
- Annotating or cropping the image.
- Capturing the status bar or system UI.
- Video.
- Several screenshots in one go (you can tap again; each tap adds a chip, up to the 4-attachment cap).

## Verification
- **Unit tests:**
  - capture request and response: the request numbering, a timeout with an injected clock, a blank image, and a missing file;
  - the image goes into the draft as an attachment;
  - the draft is kept while the agent runs;
  - a pre-s21 chat goes to a new chat;
  - the button's states.
- **Simulator:**
  - the stub guest answers a capture request with a fixed PNG;
  - an e2e taps the capsule button and asserts the chat composer holds one image chip;
  - `-ui-demo` scenes for the capsule with the new button, and the composer with the prefilled chip, in light, dark and AX5.
- **Device (Evan):**
  - tap the button in a built app; the chat opens with the screenshot;
  - the image shows the real app;
  - send "make this button bigger" and the agent fixes it.
