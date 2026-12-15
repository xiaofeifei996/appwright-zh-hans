# Plan: the agent drives the running app (P-11): steps, longer runs, logs

Spec: `docs/specs/2026-12-07-agent-drives-app.md` (source of truth). Branch: `feat/agent-drives-app`.
Test runner: `cd host/EditRunKit && swift test --filter <Suite>` (targeted per step). Xcode/sim builds go through
`heavy` and run in the background. Every step commits once its targeted tests pass.

## Decisions this plan makes (the spec leaves them open)
- **Ids are stateless.** Before each step the guest walks the tree again and numbers the elements in walk order. Each
  line in `tree.txt` gets its `[n]`. The guest keeps no memory between calls, so a list from an earlier launch still
  resolves by id, then by label.
- **Resolution order:** the label at `id` matches → act. Otherwise exactly one element has that label → act on it.
  Otherwise, if `id` exists → `stale`, and if it doesn't → `notFound`. Labels match after the same cleaning
  (`OSWClean`). An empty label never matches.
- **`noEffect`:** the action ran, but every path failed, or the tree is byte-identical after settle. `back` with
  nothing to pop or dismiss is also `noEffect`.
- **Host-only statuses:** `timeout` (no answer within 2.5 s) and `notRun` (the steps after a timeout, a crash or a
  user stop). A timeout ends the sequence.
- **Tree lines carry the value** when there is both a label and a value: `[7] Toggle "Done" = "1" (16,300 361×44)`.
  Without it, neither the agent nor the e2e can see that a toggle flipped. **The orchestrator should confirm this.**
- **Final image:** the host appends an internal trailing `shot` when the last step isn't one. It doesn't count toward
  the 8 steps. Image cap per call is 3: the final state always goes, earlier `shot`s fill the other 2 in order, and
  any further ones say "image omitted (cap)".
- **Memory note:** shown when the peak delta is ≥ 100 MB (`AgentRunPresentation.peakNoteBytes`). Hang note: any
  hang ≥ 2 s.
- **The walk follows the accessibility modal rule.** If a view has `accessibilityViewIsModal` (alerts do), only the
  topmost such subtree is listed, as VoiceOver does. Windows come from every connected scene, sorted by
  `windowLevel`.
- **Widening P-10's screenshot bound.** `run` now takes 30 s, and the screenshot is scheduled at
  `seconds·1000 − 500` ms. P-10's 0–10000 ms bound (LCBootstrap and `kMaxDelaySeconds`) therefore widens to
  0–30000. This is recorded under P-11.

## Step 1: the step model and validation (EditRunKit)
- New `Agent/AgentRunStep.swift`:
  - `enum AgentRunStep: Codable, Equatable { tap(id,label) | scroll(id?, dir) | type(id, text, clear) | back | wait(ms) | shot }`.
  - `AgentRunSteps.parse(JSONValue?) -> Result<[AgentRunStep], AgentRunStepError>`.
  - Caps: ≤ 8 steps, `wait` 1–2000 ms, `id` 0–399 (the guest's `kMaxNodes`), label ≤ 80 chars, text ≤ 500 chars,
    `dir` ∈ up/down. Unknown ops and extra keys are refused.
  - Each error carries a one-line message for the model.
- **Failing test:** `AgentRunStepTests`: 9 steps refused; `wait` 2001 refused; missing label on `tap` refused; `scroll`
  without id accepted; `type.clear` defaults to false; the round trip encodes to the guest's `.act` JSON.
- **Verify:** `swift test --filter AgentRunStepTests`.

## Step 2: the id/label resolver as shared C (GuestCapture target)
- New `Sources/GuestCapture/osw_resolve.c` and `include/osw_resolve.h`:
  - `int osw_resolve(const char *const *labels, size_t count, int id, const char *label)`.
  - Returns the index, `OSW_RESOLVE_STALE` (−1) or `OSW_RESOLVE_NOT_FOUND` (−2).
  - Pure and allocation-free. The guest (GuestAct.m) calls it.
- Add `"GuestCapture"` to `EditRunKitTests`' dependencies in `Package.swift`.
- **Failing test:** `ElementResolveTests`, with the fixture tree from the e2e list screen:
  - the id matches;
  - the id shifted by one with a unique label → the new index;
  - the label duplicated (two "Delete") → stale;
  - the id out of range with no label → notFound;
  - an empty label never matches.
- **Verify:** `swift test --filter ElementResolveTests`.

## Step 3: ScreenTree renders ids (EditRunKit)
- `ScreenTree.summary`:
  - The guest line `<indent>[n] Type "label"[ = "value"] x,y,w,h[ control]` becomes
    `<indent>[n] Type "label"[ = "value"] (x,y w×h)`.
  - Lines without `[n]` pass through unchanged. The 4 KB cap and the truncation rule are unchanged.
- **Failing test:** `ScreenTreeTests`: the id line format; a value shown; a malformed id passed through; the cap still
  holds whole lines.
- **Verify:** `swift test --filter ScreenTreeTests`.

## Step 4: extract the tree walk and add ids, values, windows and modal (ObjC, refactors P-10)
- New `host/GuestShot/GuestTree.{h,m}`:
  - `OSWTreeWalk(NSArray<UIView*> *roots) -> OSWTreeSnapshot`: `{text, elements[] (object, label, frame), labels for osw_resolve}`.
  - It numbers every listed element, writes `[n]` and `= "value"`, follows the modal rule, and walks all scene windows.
  - It keeps P-10's limits (`kMaxNodes` 400, depth 24, 4 KB, 80 chars). Elements past the 4 KB text cap still get
    numbers, so resolution matches the walk.
- `OSWDefaultRoots()` returns the visible windows of every connected scene by level. It replaces `OSWKeyWindow` for
  the tree; the PNG still draws the key window.
- `GuestShot.m` calls `OSWTreeWalk`; the duplicated walk is deleted.
- Update `StubLaunchScript.stubTree` to the id format.
- **No unit test** (UIKit). **Verify:**
  - `heavy scripts/sim-screenshot-e2e.sh` still passes: the tree reaches the model with ids.
  - EditRunKit `ScreenTreeTests` stay green.

## Step 5: the hang and memory C core (GuestCapture, macOS-testable)
- New `Sources/GuestCapture/osw_watch.c` and `include/osw_watch.h`:
  - `osw_watch_start(dir)` / `osw_watch_stop()` (re-pointable, since the sim stub runs in-host). The real guest calls
    start once.
  - A pthread pings the main queue every 250 ms. With no pong for ≥ 2 s, it:
    - suspends the main mach thread (captured at start) and walks its frame-pointer chain (arm64 and x86_64, bounded
      to 32 frames, reads via `vm_read_overwrite`), then resumes it;
    - symbolicates with `dladdr` after resuming;
    - writes the record when the hang ends, as `hang <ms>\n<frames>` appended to `hangs.txt` (≤ 8 hangs, ≤ 16 KB).
  - Each tick samples `phys_footprint` (`TASK_VM_INFO`). `memory.txt` holds `baseline <bytes>\npeak <bytes>` and is
    rewritten atomically at most once a second when the peak rises.
- **Failing test:** extend `GuestCaptureProbeTests`:
  - a new probe mode blocks the main queue for 2.5 s → `hangs.txt` has a single hang ≥ 2000 ms whose frames include
    the probe's blocking function;
  - a 200 ms block records nothing;
  - allocating and touching 64 MB raises the peak by ≥ 60 MB.
- **Verify:** `swift test --filter GuestCaptureProbeTests`.

## Step 6: read the diagnostics and build the Logs tail (EditRunKit)
- New `Runtime/GuestDiagnostics.swift`:
  - `GuestDiagnostics.read(captureDirectory:)` goes through `ConfinedFile`: `oslog.txt` ≤ 64 KB, `hangs.txt` ≤ 16 KB,
    `memory.txt` ≤ 1 KB.
  - Pure `parse(...) -> GuestDiagnostics { logLines, logCount, hangs: [(ms, frames)], peakDeltaBytes }`.
  - `AgentAppRunResultText.logsSection(_:)` keeps the last ≤ 40 lines and ≤ 2 KB on whole lines, with
    `Logs: N entries (showing M)`, `hangs: K, longest X.X s` plus ≤ 8 frames, and `memory: peak +N MB over launch`.
- **Failing test:** `GuestDiagnosticsTests`: the 41-line and 2 KB caps; malformed files ignored (nil, no throw);
  counts correct; a hang shown at one decimal place.
- **Verify:** `swift test --filter GuestDiagnosticsTests`.

## Step 7: the guest side of P-11 (ObjC) and its PATCHES entry
- New `host/GuestShot/GuestAct.{h,m}`:
  - `osw_act_handle(dir, token, OSWActContext *ctx)`. The context gives `roots()` (views) and `topController()`; the
    default is `OSWDefaultRoots` plus the key window's root VC chain. The sim stub injects its own.
  - It reads `req-<token>.act` (≤ 16 KB, JSON, re-validated with the Step 1 caps, ≤ 8 + 1 steps).
  - It runs the steps one at a time, asynchronously on the main queue, and never spins the run loop.
  - **tap:** `accessibilityActivate` → `UISwitch` toggle + `.valueChanged` → `UIControl` `.touchUpInside`.
  - **scroll:** the nearest `UIScrollView` (an ancestor of the id's element, or else the largest visible one) moves by
    0.8 × height, clamped to the content. The fallback is `accessibilityScroll:`.
  - **type:** `becomeFirstResponder`; with `clear`, `selectAll:` then `deleteBackward`; then `insertText:` on the
    `UIKeyInput`.
  - **back:** walk up from the top VC's view calling `accessibilityPerformEscape` → pop the topmost
    `UINavigationController` with > 1 VCs → dismiss the top presented VC.
  - **wait:** `dispatch_after`. **shot:** `OSWRenderPNG` of the key window.
  - **settle:** walk every 50 ms until two walks match, at most 500 ms.
  - Each step writes `req-<token>-<i>.json` (`{status, tree}`, atomic rename). A shot then writes
    `req-<token>-<i>.png`, last.
- In `GuestShot.m`, the scan classifies `req-<uuid>` (shot) and `req-<uuid>.act` (act). Both share `OSWClaim` and the
  200-request cap, so the triggers are unchanged.
- New `host/GuestShot/GuestDiag.{h,m}`: `osw_diag_start(dir)` / `osw_diag_stop()`.
  - `[OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier]`, polled every 0.5 s on a utility queue from the
    last seen date.
  - It drops subsystems with the prefix `com.apple.` and an exact deny-list of LiveContainer/Appwright host
    subsystems. Check the list against the guest bundle-ID scheme, so the guest's own `Logger(subsystem: bundleID)`
    lines survive.
  - It appends `HH:mm:ss.SSS <level> [subsystem/category] message` to `oslog.txt` (≤ 64 KB, truncation marker).
  - It starts `osw_watch_start(dir)`. If the store fails, it writes one line saying so to `oslog.txt`, so the host can
    report "Logger unavailable".
- **P-11 hunk in `LCBootstrap.m`:**
  - inside the P-09 `oswRunUUID` block, after `osw_shot_listen`, call `osw_diag_start(<capture dir>)`;
  - widen the `oswShotAtMs` bound to 0–30000, and set `kMaxDelaySeconds` to 30.
- **PATCHES.md:** add the row below, plus "Our files" entries for `GuestTree`, `GuestAct`, `GuestDiag`, `osw_watch.c`
  and `osw_resolve.c`.
  > | P-11 | `LiveContainer/LCBootstrap.m` | Agent UI driving + logs/hangs/memory (`docs/specs/2026-12-07-agent-drives-app.md`). | Inside the P-09 `oswRunUUID` block, after `osw_shot_listen`: `osw_diag_start(<capture dir>)` (OSLogStore poll, main-thread watchdog, `phys_footprint` peak → `oslog.txt`/`hangs.txt`/`memory.txt`). Widens P-10's `oswShotAtMs` bound to 0–30000 ms (run windows are now up to 30 s). Actions ride P-10's listener: the scan also accepts `req-<uuid>.act` and calls `osw_act_handle`, which answers `req-<uuid>-<i>.json` (+ `.png` for shots, last); accessibility activation and UIControl actions only, no touch synthesis. Already-patched file, so the `--check` list is unchanged. |
- **Verify:**
  - `heavy scripts/build-host.sh` (sim) compiles.
  - `vendor-lc.sh --check` passes.
  - Behavior is proven in Step 13.

## Step 8: the host step driver (EditRunKit, injected clock)
- New `Runtime/GuestStepDriver.swift` (`@MainActor`), modelled on `OnDemandShot`:
  - Injected: `makeToken`, `trigger`, `isAlive`, `isHidden`, `tick`, `now`, and a `ScreenshotProcessing`.
  - Before writing anything, it refuses if any `req-<token>(.act|-<i>.json|-<i>.png)` already exists.
  - It writes `.act` through `ConfinedFile`, then triggers.
  - For each step it waits for `-<i>.json` (and `-<i>.png` for shots) up to 2.5 s, with a 25 s total budget.
    Answers are read with `ConfinedFile` (json ≤ 8 KB, png ≤ 25 MB, processed).
  - Guest statuses outside the four allowed values → `noAnswer`.
  - Returns `[AgentStepResult {step, status, tree?, shot?}]`.
  - A death → the remaining steps are `notRun` and `ended: .exited`; a hide → `.hidden`. It always cleans up regular
    files.
- **Failing test:** `GuestStepDriverTests`, with a fake folder and fake time:
  - the per-step timeout at exactly 2.5 s with no real sleep;
  - the total-budget cut-off;
  - planted answer → refused;
  - bogus status → `noAnswer`;
  - an oversized json is ignored;
  - death mid-sequence → `notRun`;
  - a shot step waits for its png.
- **Verify:** `swift test --filter GuestStepDriverTests` (it must run in well under 1 s).

## Step 9: the request, the report and result assembly (EditRunKit)
- `AgentAppRunRequest.steps: [AgentRunStep]`.
- `AgentAppRunReport` gains `steps: [AgentStepResult]`, `shots: [CapturedShot]` and `diagnostics: GuestDiagnostics?`.
- `AgentAppRunResultText.text` adds the per-step lines (`step 2 tap "Add": ok` + the step's element list, each ≤ 4 KB)
  and the Logs section.
- `ScreenshotResult`:
  - `defaultLimit` goes from 6 to 12;
  - `make(base:captures:used:limit:perCall: 3)` applies the image rule from the Decisions section;
  - tool results carry `[ScreenshotRef]`;
  - update the Anthropic encoding to emit several image blocks;
  - generalize the s22 history stubbing in `AgentRunner.swift` to arrays, with the same rule.
- **Failing test:** `AgentRunnerRunTests` / `AgentRunnerScreenshotTests`:
  - 4 shots → 3 images, the final one kept;
  - the 13th image in a request is stubbed;
  - the status text for every status;
  - the Logs tail cap appears in the text;
  - old single-screenshot threads still decode.
- **Verify:** `swift test --filter "AgentRunnerRun|AgentRunnerScreenshot|AgentThreadCodec"`.

## Step 10: tool definition, parsing and prompt (EditRunKit)
- `AgentTools.swift:95`:
  - `seconds` becomes "2 to 30. Default 5. Time before steps start".
  - Add the `steps` array parameter, reusing `ask_user`'s array schema kind, with the op shapes from the spec.
  - Parse `.run(seconds:screenshot:steps:)` (line 315). Invalid steps → a tool error, with no launch.
  - Clamp `seconds` in the same place the 2–10 clamp lives.
- `AgentPrompt.swift:~88-89`: replace "you can't tap or scroll" with the spec §7 lines (check the main flow with steps;
  labels from the latest list; add accessibility labels; the can't-do list; `stale` → re-read).
- **Failing test:** `AgentPromptTests` checks the new lines and that the old line is gone. `AgentToolsTests` (or
  `AgentRunnerRunTests`) checks:
  - `seconds` 30 accepted and 31 clamped or refused, matching today's behavior at 10;
  - the steps reach the request.
- **Verify:** targeted `swift test`.

## Step 11: host wiring, check banner and touch blocking
- `AgentAppCheckRunner.perform`, after `launcher.watch(for:)`:
  - On `.windowElapsed` with steps, build a `GuestStepDriver`. Its trigger is the existing `osw.shot.<runId>`
    Darwin post; its liveness and hide checks come from the launcher.
  - Run it **before** the guest is stopped. Copy the step PNGs and trees into `app-run-<n>/step-<i>.{png,jpg,txt}`
    (the `collectShot` pattern).
  - Fold a step-driver end of `.exited` / `.hidden` into `classify`.
  - Read `GuestDiagnostics` before the stop.
- `AgentCheckTracker`:
  - `stepsStarted(count)` and `stepFinished(i)`: a new phase `.driving(step, of)`. `blocksTouches` stays true until
    `.done`.
  - The banner shows "Checking step 2 of 5" in place of the drained ring, and keeps Stop Check.
- **Failing test:** `AgentCheckTrackerTests`: the driving phase keeps `blocksTouches`; Stop during driving → `.hidden`;
  the ring isn't shown after the window.
- **Verify:** targeted tests, then `heavy scripts/sim-agent-check-screens.sh` (banner screens unchanged plus a new
  driving frame).

## Step 12: feed rows and -ui-demo scenes
- `AgentLogEntry.ranApp` gains `steps: [StepLine]?`, `shots: [ScreenshotRecord]?`, `hangMs: Int?`, `peakBytes: Int?`
  (all `decodeIfPresent`).
- `AgentLogPresentation` sub-line copy:
  - `Tapped Add`, `Scrolled down`, `Typed "Juice" in New item` (text cut to 24 characters), `Went back`,
    `Waited 0.5 s`, `Took a screenshot`;
  - failures: `Tapped Add — label changed`, `— not found`, `— no change`, `— no answer`, `Skipped`;
  - notes: `Hang 2.4 s`, `Peak 180 MB`.
- `RunScreenshotViews` shows up to 3 thumbnails in a row, each opening the existing viewer.
- `UIDemo+Steps.swift` scenes:
  - `agent-steps` (6 sub-lines + 3 thumbnails);
  - `agent-steps-failed` (stale, notFound, timeout, notRun);
  - `agent-run-hang` (Hang + Peak notes, no steps).
- `scripts/sim-agent-steps-screens.sh` captures them in light, dark and AX5 (modelled on
  `sim-screenshot-button-screens.sh`).
- **Failing test:** `AgentRunPresentationTests` / `AgentLogPresentation` tests: the copy for each op and status, the
  hang/peak thresholds, an old thread without steps rendering as before.
- **Verify:** targeted tests, then `heavy scripts/sim-agent-steps-screens.sh`. Inspect the PNGs at native pixels
  (AX5 wrapping, no clipped thumbnails).

## Step 13: fixture guest and simulator e2e
- New `host/Sources/Runtime/FixtureGuestApp.swift` (SwiftUI, in `UIHostingController`):
  - a `NavigationStack` `List` "Milk", "Eggs", "Bread", each a `NavigationLink` to a Detail screen;
  - Detail: SwiftUI `Toggle("Done")` and a UIKit `UISwitch` "Remind" (`UIViewRepresentable`, labelled), which covers
    the UIControl fallback;
  - `TextField("New item")` + `Button("Add")` that appends;
  - `Button("Delete all")` → `.alert("Delete all?")` with Delete and Cancel;
  - enough rows to scroll;
  - `Logger(subsystem: "fixture.todo", category: "app").info("fixture launched")` on appear;
  - when `StubLaunchScript.hangAfterMs` is set, `Thread.sleep(3)` on the main queue 1 s after appearing.
- `StubGuestRuntime`:
  - `content = FixtureGuestApp.controller` for this scenario;
  - on start, `osw_diag_start(captureDir)`; on end, `osw_diag_stop()`;
  - `StubShotResponder` also recognizes `req-<uuid>.act` and calls the **real** `osw_act_handle`, with
    `OSWActContext` roots = the stub controller's view plus the fixture's presented-VC chain, and topController = the
    fixture's hosting controller.
  - So only the trigger and scan are stub code; parse, act, settle and answers are the shipping ObjC.
- New `host/Sources/AgentStepsE2E.swift` (ScriptedBackend) + `EditRunKit/Agent/AgentE2EStepsEvidence.swift` (a pure
  verdict, unit-tested like `AgentE2EScreenshotEvidence`):
  1. build → `run(seconds 2, screenshot:true)` → the tree has ids.
  2. `run(steps: tap "Milk", tap "Done", tap "Remind", shot, back)` → all `ok`.
     - The tree after step 1 has a `Toggle "Done"`.
     - "Done" and "Remind" values flip.
     - The tree after back has the list.
     - 2 images.
  3. `run(steps: type "New item" "Juice" clear, tap "Add", scroll down, tap "Delete all", shot, tap "Cancel",
     tap [3] "Nope")` →
     - "Juice" in the tree;
     - the alert tree lists only the alert (modal rule);
     - the last step is `stale`/`notFound`;
     - 2 images.
  4. `run(seconds 6)` with `hangAfterMs` → Logs contain `fixture launched` and `hangs: 1, longest ≥ 2.9 s`.
  5. The feed shows the sub-lines. The banner was up and blocking touches across every step.
- `scripts/sim-agent-steps-e2e.sh` (modelled on `sim-screenshot-e2e.sh`) prints the verdict JSON and exits non-zero on
  failure.
- **Failing test:** `AgentE2EStepsEvidenceTests` (verdict logic) before the script exists. The script itself fails
  first against the Step 12 stub with no act handler.
- **Verify:** `heavy scripts/sim-agent-steps-e2e.sh`.

## Step 14: integration gate (once, load-aware)
- Full `swift test` in `host/EditRunKit`, including `GuestCaptureProbeTests`.
- These simulator scripts must pass, each under `heavy`, backgrounded: `sim-agent-steps-e2e.sh`,
  `sim-agent-steps-screens.sh`, `sim-screenshot-e2e.sh`, `sim-agent-e2e.sh`, `sim-agent-chat-e2e.sh`,
  `sim-agent-check-screens.sh`, `sim-agent-feed-screens.sh`, `sim-screenshot-button-screens.sh`,
  `sim-crash-screens.sh`, `sim-e2e.sh`.
- `vendor-lc.sh --check`.
- Device IPA via `scripts/build-device-ipa.sh` (no outer `heavy`).
- Shut down every simulator UDID booted.
- Review: dispatch a `review` (P0/P1 + realistic-user bar). Send GuestAct/GuestDiag/osw_watch to
  `review.concurrency` (cross-thread suspend, main-queue chaining).

## Device-only unknowns (Evan's batch test; nothing above waits on them)
- Whether `OSLogStore(.currentProcessIdentifier)` returns entries inside LiveProcess. If not, `oslog.txt` carries the
  "unavailable" line and the Logs section says so; stdout and hangs still work.
- Whether `accessibilityActivate` works on SwiftUI List rows and NavigationLinks (and on alert buttons). The fallback
  exists only for UIControls; if rows fail, revisit touch synthesis (out of scope here).
- Whether the Darwin notification `osw.shot.<runId>` crosses into the extension. The vnode folder watch covers it if
  not.
- The watchdog's `thread_suspend` / `vm_read_overwrite` of the main thread under the guest's sandbox and signing.
- Device test: "a to-do app with a detail screen" → the feed shows tap-in, back, thumbnails.

## Resolved (orchestrator)
- Tree lines carry values (`= "1"`): approved; it's needed to verify toggles.
- `wait` steps get `ms + 2.5 s` as their per-step timeout; other steps 2.5 s.
- OSLogStore filter: drop only `com.apple.*` and the exact host/LiveContainer subsystems; never filter by the guest bundle-ID prefix. Add a unit-level check of the deny-list against a guest bundle ID.
- `run` can last ~55 s: confirm the agent's tool timeout and background budget cover it; raise them if not and note it in the commit.
- The stub-guest hang freezing the sim host is accepted (sim artefact only).
- Review: GuestAct/GuestDiag/osw_watch go to review.concurrency (thread suspend: no locks or allocation while suspended).
- Branch: use the dispatch worktree's branch.
