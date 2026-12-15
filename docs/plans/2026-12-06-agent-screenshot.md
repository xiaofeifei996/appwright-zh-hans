# Agent screenshots of the running app: implementation plan

Spec: `docs/specs/2026-12-06-agent-screenshot.md`. If this plan and the spec disagree, the spec wins. Branch: `feat/agent-screenshot`.

## Ground rules
- **TDD:** every EditRunKit step starts from a failing test in `EditRunKitTests`, written in the style of the neighbouring files. Run it with `swift test --package-path host/EditRunKit --filter <Suite>`.
- **Host target:** this code has no unit tests. It is verified by building it and by the simulator e2e.
- **Guest code (ObjC/C):** it cannot be unit-tested on the simulator, because `StubGuestRuntime` runs no guest code. It is kept small on purpose. The only proof that it works is Evan's batch device test.
- **Code shape:** dependency injection throughout. Nothing calls the live API. Files stay under about 400 lines. New runner logic goes in `AgentRunner+Screenshot.swift`.

## Data shapes
- **`tree.txt`:** the guest writes it and caps it at 4096 bytes.
  - Line 1 is `screen <w>x<h>`, in points.
  - Each later line is `<2·depth spaces><Type> "<label or text>" <x>,<y>,<w>,<h>[ control]`.
- **`ScreenshotRef`:** a Codable, Sendable struct in EditRunKit with these fields:
  - `run`: the `app-run-<n>` folder name;
  - `file`: a path relative to the runs root, e.g. `<ts>-agent-<mod>/app-run-3/shot.jpg`;
  - `bytes`, `width`, `height`;
  - `screen`: the formatted `Screen (393×852 pt):\n…` text.
- **Shot timing:** `shotAtMs = seconds*1000 − 500`, measured from when the guest bootstrap reads `userInfo`.

### tool_result sent to the API

**Image case.** `ScreenshotExpander` builds this from the stored `.toolResult(…, screenshot: ref)`:
```json
{"type":"tool_result","tool_use_id":"toolu_…","is_error":false,
 "content":[
  {"type":"text","text":"<existing AgentAppRunResultText>"},
  {"type":"text","text":"Screen (393×852 pt):\nText \"Groceries\" 16,59,361,41\n  Button \"Add\" 329,59,44,44 control\n…"},
  {"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"<shot.jpg>"}}]}
```

**Fallback cases.** These stay a plain-text `.toolResult` with no ref. The text is the existing text plus `\n` plus one of the following:

| Case | Appended text |
|---|---|
| PNG missing | `No screenshot: the app exited before the capture time.` |
| Image is blank | `Screenshot came back blank.` then `\n<Screen … block>` if the tree is non-empty (the tree is factual, and no image is sent) |
| Cap reached | `No screenshot: the limit of 6 per request is reached.` |

**Stubbed case** (from an earlier request, or beyond the last 3 in this request): the existing text, then `\n[Screenshot from an earlier run; run again with screenshot: true to see the current screen.]`. The `screen` block is dropped together with the image, because it is just as stale.

## Steps

### 1. Tool schema and validation
- **Files:**
  - `AgentTools.swift`: `ToolCall.run(seconds:screenshot:)`, plus a `Parameter("screenshot", kind: .boolean, isRequired: false)` in `definitions` at :86;
  - `ToolValidator` "run" case at :277.
- **Failing test (`ToolValidatorTests`):**
  - `screenshot` defaults to false;
  - `true` parses;
  - a non-bool value is a validation error.
- **Verify:** the suite passes, and the spec JSON contains a boolean `screenshot` property.

### 2. ScreenTree: parse, format and cap
- **New file:** `Agent/ScreenTree.swift`, with `static func summary(_ raw: String, cap: Int = 4096) -> String?`. It returns `nil` when the header is missing, and adds `… (truncated)` when over the cap. The host re-caps even though the guest already caps.
- **Failing tests (`ScreenTreeTests`):**
  - the header becomes `Screen (393×852 pt):`;
  - lines pass through;
  - a 6 KB input comes out at 4096 bytes or less, cut on a line boundary;
  - a garbage header gives nil;
  - an empty body gives `no elements found`.

### 3. Blank detection and ScreenshotProcessor
- **New file:** `Attachments/BlankImage.swift`, with `static func isBlank(rgba: [UInt8], tolerance: UInt8 = 3) -> Bool`.
  - The tolerance is a named constant. It exists because drawHierarchy antialiasing and the colour-space conversion can shift a solid fill by a level or two.
- **New file:** `Attachments/ScreenshotProcessor.swift`.
  - Protocol: `protocol ScreenshotProcessing: Sendable { func process(png: Data) throws -> ProcessedShot }`.
  - `ProcessedShot` holds `jpeg: EncodedImage?` and `blank: Bool`.
  - Default implementation `ImageIOScreenshotProcessor(reencoder: any ImageReencoding = ImageIOReencoder())` downsamples to 32×32 RGBA, calls `isBlank`, then calls `reencoder.jpeg`, which applies ImageFit.
- **Failing tests:**
  - **`BlankImageTests`:** uniform pixels are blank, pixels within tolerance are blank, and a single off-colour pixel region is not.
  - **`ScreenshotProcessorTests`:** a generated two-colour PNG (CG works on macOS) gives `blank == false` and a jpeg through `FakeImageReencoder`; a solid PNG gives `blank == true` and a nil jpeg; undecodable data throws.

### 4. ScreenshotRef and the ContentBlock field
- **Files:** `AgentMessage.swift`.
  - Add `screenshot: ScreenshotRef? = nil` to `.toolResult`.
  - Fix every pattern match: the AttachmentExpander/Compactor, the encoders, and the log.
  - Use an optional Codable key so old `thread.json` files still decode.
- **Failing test (`AgentMessageTests`, or wherever ContentBlock coding is tested):**
  - a round trip keeps the ref;
  - an old JSON blob without the key decodes with `screenshot == nil`.

### 5. Result builder (pure)
- **New file:** `Agent/ScreenshotResult.swift`.
  - Signature: `static func make(base: String, capture: CapturedShot?, capReached: Bool) -> (text: String, ref: ScreenshotRef?, record: ScreenshotRecord?)`.
  - `CapturedShot` holds `run`, `file`, `bytes`, `width`, `height`, `blank`, and `screen: String?`.
- **Failing tests (`ScreenshotResultTests`), one per row:**
  - image → ref set, text unchanged;
  - missing PNG → the missing text;
  - blank → the blank text plus the tree, and a nil ref;
  - cap → the cap text;
  - a long tree is capped through step 2.

### 6. Runner wiring
- **Files:**
  - `AgentAppRun.swift`:
    - `AgentAppRunRequest.screenshot: Bool`;
    - `AgentAppRunReport.shot: CapturedShot?`;
    - `AgentAppRunReport.shotState: .captured | .missing | .notRequested`.
  - `AgentRunnerCaps.swift`: `maxScreenshots = 6`.
  - `AgentRunner+Screenshot.swift`:
    - counts screenshot requests;
    - past the cap, sends `screenshot: false` to the handler and appends the cap text;
    - appends `.toolResult(…, screenshot: ref)`;
    - pushes `ScreenshotRecord`;
    - adds the `screenshot` ref to the log entry.
  - `AgentLogEntry.Kind.ranApp` gains `screenshot: ScreenshotRef?`, as an optional Codable key.
- **Failing tests (`AgentRunnerRunTests`, using the existing probe/fake `AgentRunHandler`):**
  - `run(screenshot:true)` passes the flag through;
  - a report with a shot produces a tool_result carrying the ref;
  - the 7th request gets the cap text and its handler receives `screenshot:false`, with injected `Caps(maxRuns: 10, maxScreenshots: 6)`;
  - a missing shot produces the fallback text.

### 7. History compaction and expansion
- **New file:** `Attachments/ScreenshotHistoryCompactor.swift`, with `static func compact(_ m: [AgentMessage], requestStart: Int, keepLast: Int = 3)`. It stubs every ref before `requestStart`, and every ref after it except the last 3.
- **New file:** `Attachments/ScreenshotExpander.swift`.
  - Inject `protocol ScreenshotStore: Sendable { func read(_ ref: ScreenshotRef) -> Data? }`.
  - The expander emits the 3-part JSON shown above.
  - A missing file becomes `Screenshot from <run> is no longer available.`
  - It base64-encodes the stored `shot.jpg` without re-encoding it, so the bytes stay stable for the prompt cache.
- **Wiring:** `AgentRunner.apiMessages()` at :462 runs the Web compactor, then the Attachment compactor, then the **Screenshot compactor**, then attachment expansion, then **screenshot expansion**.
- **Failing tests:**
  - **`ScreenshotHistoryCompactorTests`:** earlier requests are stubbed; 5 refs within a request keep the last 3; compaction is idempotent.
  - **`ScreenshotExpanderTests`:** the exact JSON shape (one image block and two text blocks), a missing file, and stubbed refs left untouched.
  - **`AgentRunnerRunTests`:** the API copy contains 3 or fewer image blocks after 5 shots.

### 8. agent.json
- **Files:** `AgentRunRecord.swift`, adding `screenshots: [ScreenshotRecord]?`, where `ScreenshotRecord` is `{runId, bytes, blank}` and `runId` is `app-run-<n>`.
- **Failing test (`AgentRunRecordTests`):** encodes the key when present, omits it when nil, and old JSON still decodes.

### 9. Prompt
- **Files:** the run line in `AgentPrompt.swift:31`, plus one new line containing the 3 spec bullets: when to take a screenshot, not on every run, and launch state only with no tapping or scrolling.
- **Failing test (`AgentPromptTests`):** contains-assertions for `screenshot: true`, "Don't take a screenshot on every run", and "can't tap or scroll".

### 10. Host plumbing (no unit tests: build, then the step 12 e2e)
- **Spec and request:**
  - `GuestRuntime.swift`: add `GuestLaunchSpec.shotAtMs: Int?`.
  - `GuestLauncher.captureSpec` at :470 sets it from the request.
  - `launchForCheck` in `AgentAppLaunching` gains `screenshot:`.
- **Bridge:**
  - `LCRuntimeBridge.swift:41`;
  - `LCRuntimeHost.h:18-20` and `LCRuntimeHost.m:46-64` gain a `shotAtMs` NSNumber;
  - the `AppSceneViewController.h:37` init gains `shotAtMs:`.
- **P-10 host hunk** at `AppSceneViewController.m:77-80`: `if (shotAtMs) userInfo[@"oswShotAtMs"] = shotAtMs;`, tagged `ondeviceswift P-10`.
- **Read-back:** `GuestLauncher.readCapture` at :502-521 reads `shot.png` and `tree.txt` and copies them into `runDirectory`.
- **Processing in `AgentAppCheckRunner`:**
  - after the watch, call the injected `ScreenshotProcessing`;
  - write `shot.jpg` next to `shot.png`;
  - fill `report.shot`.
- **Grace wait.** If a shot was requested, the app is alive and `shot.png` is absent, poll for at most `shotGraceMs = 750`. This covers launch latency, because the guest's clock starts later than the host's.
  - Put the polling in EditRunKit `ShotAwaiter(clock: any Clock<Duration>, probe:)`.
  - **Failing test (`ShotAwaiterTests`, test clock, no real sleeps):** returns at once when the file is present; gives up at the deadline.
- **Verify:** `xcodegen` and a Debug simulator build succeed. Run the build with `heavy`, in the background.

### 11. Guest capture: LiveContainer patch P-10 (device only, minimal)
- **New "our" files:** `host/GuestShot/GuestShot.{h,m}`, with `void osw_shot_schedule(const char *dir, double delaySeconds);`.
  - Schedules a `dispatch_after` on the main queue. The extension's main runloop spins, as shown at LCBootstrap :881/:924.
  - Finds the key window: `connectedScenes`, then the `UIWindowScene` key window, then the first window.
  - Renders with `UIGraphicsImageRenderer` (scale ≤ 2) and `drawHierarchy(in:afterScreenUpdates:YES)`.
  - Walks the tree through the accessibility API (`accessibilityElements`, `accessibilityElementCount`), falling back to UIView subviews, and writes `tree.txt`, capped at 4096 bytes.
  - Writes `shot.png.tmp` and renames it to `shot.png` last, so the presence of `shot.png` means both files are complete.
  - Does nothing if the process is exiting. A crash leaves no files.
- **Bootstrap hunk** at `LCBootstrap.m:620-622`, after `osw_capture_install`:
  - read `requestInfo[@"oswShotAtMs"]` as an NSNumber;
  - reject anything outside 0–10000;
  - call `osw_shot_schedule(captureDir…, ms/1000.0)`.
- **Wiring:** `host/project.yml`, next to :168 and :29, adds `host/GuestShot` to `LiveContainerShared` and its header path. It must stay out of the SwiftPM GuestCapture target, which `swift test` compiles on macOS, where UIKit is unavailable.
- **Docs:** `vendor/LiveContainer/PATCHES.md` gains a P-10 table row (ID | Files | Why | Hunks) and lists GuestShot under "Our files". Rebuild per `UPSTREAM.md`: `scripts/vendor-lc.sh lc --check` should show only documented hunks.

### 12. Stub guest and simulator e2e
- **`StubLaunchScript.swift:20-33`:** when `spec.shotAtMs != nil`, write a fixed `tree.txt` and a non-blank generated `shot.png` (two-colour CG, no binary fixture). This mirrors the guest, which writes nothing unless asked.
- **`host/Sources/AgentE2E.swift`:** add a scripted step `.toolUse(name:"run", input:{"screenshot":true})`, then assert on `backend.requests.last` that exactly one tool_result has `content` with 1 image block and a text block starting `Screen (`.
- **Verify:** `heavy scripts/sim-agent-e2e.sh`, run in the background, prints `AGENT E2E PASS`. Afterwards, shut down only the UDIDs you booted.

### 13. Feed thumbnail
- **`AgentLogPresentation.swift`:**
  - `AgentLogRow.screenshot: ScreenshotRef?`, following the `fileChange`/`buildFailure` pattern at :96-125;
  - set from `.ranApp` at :195.
  - **Failing test (`AgentLogPresentationTests`):** a ranApp with a ref yields the row payload; blank or missing yields none.
- **`host/Sources/UI`:**
  - `RunScreenshotThumbnail`: about 44 pt, loads through `ScreenshotStore`, falls back to a symbol;
  - `ScreenshotViewer`: a sheet with a scaled-to-fit image and Done;
  - the `AgentLogRowView` branch at `AgentLogView.swift:76`.
  - Tap opens the viewer. VoiceOver label: "Screenshot from run N".

### 14. Demo scene
- **`UIDemo.swift:10`:** add `agentRunScreenshot = "agent-run-screenshot"`. Seed it in `UIDemo+Screenshot.swift` with one run that has a generated JPEG and one blank run.
- **`scripts/sim-agent-feed-screens.sh`:** add the scene to get light, dark and AX5 images in `work/dist/screens/`. The orchestrator posts them to Evan.
- **Simulator hygiene:** shut down the booted UDID afterwards.

### 15. Integration gate
- Run the full `swift test --package-path host/EditRunKit` (check the load average first).
- Run `sim-agent-e2e.sh` and `sim-agent-chat-e2e.sh`.
- Review: send the whole diff to `review`, and the guest/patch hunks to `review.security`, because they parse untrusted `userInfo` and write files.
- Commit logically per step.

## Risks
- **drawHierarchy may come back blank in the scene-hosted guest.** This is the spec's main uncertainty. The blank fallback text covers it. If it happens, try `layer.render(in:)` next.
- **The SwiftUI accessibility tree may be empty** while accessibility isn't loaded, giving only `no elements found`. A possible fix is to set `_AXSApplicationAccessibilityEnabled` in the guest; that is a follow-up.
- **Clock skew:** the guest's t0 lags the host's launch, so the 750 ms grace wait is what makes the timing work. On a slow launch, the result is the missing-PNG text, not a hang.
- **Changing the ContentBlock case** touches every `.toolResult` match. This is mechanical, and the compiler finds them all.

## Open questions
1. `maxRuns = 5` (AgentRunnerCaps) is below the screenshot cap of 6, so the cap can never be reached today. Options: keep 6 as a guard, or raise `maxRuns`?
2. `ScreenshotRecord.runId` is set to the `app-run-<n>` folder name, not the guest UUID. Confirm.
3. In the blank case, the plan keeps the tree text and sends no image. The spec only says "no image". Confirm.

## Resolved (orchestrator)
1. Keep `maxScreenshots = 6` as a guard. `maxRuns` stays unchanged.
2. Yes: `runId` is the `app-run-<n>` folder name.
3. Yes: in the blank case, keep the tree text and send no image.
- Work happens in a Leo worktree, not on `feat/agent-screenshot`. The orchestrator runs step 15's gate and reviews; the implementer stops after step 14.
