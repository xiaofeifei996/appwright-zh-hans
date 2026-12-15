# Plan: local notifications in built apps (P-12)

Spec: `docs/specs/2026-12-07-guest-notifications.md`. The spec wins if anything here conflicts with it. Work on branch `feat/guest-notifications`, with one commit per step.
Unit tests: `cd host/EditRunKit && swift test --filter <Suite>`. Use `heavy` only for the full suite at the gate.
Sim scripts need the Debug app installed on `work/sim-udid`. Rebuild it with `scripts/build-host.sh` after any change to the host app.

## Wire format (shared by every step)
- **Request:** `notify-<UUID>.json`, at most 16 KB, in the run's capture folder, which is `<guest home>/Library/Logs/Appwright/<runId>`, the P-09/P-10 folder. Body: `{"v":1,"op":"authorize|settings|add|remove|removeAll", ...}`.
  - `add` carries `id`, `title`, `subtitle`, `body`, `sound` ("default" or absent), `badge`, and `trigger`, which is either `{"interval":s,"repeats":b}` or `{"calendar":{year?,month?,day?,weekday?,hour?,minute?,second?},"repeats":b}`.
  - `add` also carries `unsupported: [String]`. The hook fills it with the features it found: `attachments`, `customSound`, `category`, `location`, `otherTrigger`.
  - `remove` carries `ids`.
- **Reply:** `notify-<UUID>.reply`, at most 1 KB, JSON. Either `{"ok":true,"status":"authorized|denied|notDetermined|provisional"}` or `{"ok":false,"error":"<message>"}`.
- Fixtures go in `host/EditRunKit/Tests/EditRunKitTests/Resources/GuestNotify/*.json`, one per op plus the unsupported cases. They are the contract: the Swift decoder tests (step 1) and the ObjC hook probe (step 8) both check against them.

## Steps
**1. Request decoding and validation**
- Files: new `EditRunKit/Sources/EditRunKit/GuestNotify/GuestNotifyRequest.swift`, with `enum GuestNotifyRequest` (one case per op) and `static func decode(_ data: Data) -> Result<GuestNotifyRequest, GuestNotifyError>`. Add the fixtures.
- Failing test first: `GuestNotifyRequestTests`.
  - Each fixture decodes to its op.
  - A non-empty `unsupported` is rejected with an error that names the feature, e.g. "Attachments aren't supported".
  - Unknown `v` or `op` is rejected.
  - `id` must be 1–128 UTF-8 bytes with no control characters.
  - Strings are capped: title and subtitle at 256, body at 2048.
  - `sound` other than "default" is rejected.
  - An `add` with neither title nor body is rejected.
- Verify: the suite is green.

**2. Mapping: namespacing, triggers and userInfo**
- Files: `GuestNotify/GuestNotificationPlan.swift`.
  - `GuestNotificationID.make(projectID:id:)` produces `guest.<projectID>.<id>`. `GuestNotificationID.guestID(_:in:)` strips the prefix and returns nil for any other project.
  - `GuestTriggerSpec`: `.interval(TimeInterval, repeats:)` or `.calendar(DateComponents, repeats:)`.
  - `GuestNotificationPlan.make(request:projectID:) -> Result<Plan, GuestNotifyError>`.
  - The plan's userInfo is `deepLink = RunLink.url(projectID:)` plus `guestProject = <uuid>`.
  - Badge maps to nil, 0, or 1: any value ≥ 1 becomes 1.
- Failing test first: `GuestNotificationPlanTests`.
  - Prefixes round-trip, and an ID never matches across projects.
  - The interval must be > 0. A repeating interval must be ≥ 60 s, the iOS rule, and is rejected otherwise.
  - Calendar components are range-checked and must not be empty.
  - The userInfo deep link parses back through `RunLink.projectID(from:)`.
  - Badges are clamped.

**3. Scheduler with caps, auth and project cleanup**
- Files: `GuestNotify/GuestNotificationScheduler.swift`, a `@MainActor final class` over a new protocol `GuestNotificationCenter`:
  - `authorizationStatus()`, `requestAuthorization()`, `pending() -> [PendingGuestNotification]`, `add(Plan)`, `remove(ids:)`.
  - `PendingGuestNotification` holds id, title, body, nextFireDate and repeats, so the logic stays free of UN types.
- The scheduler's API:
  - `authorize`: the first call asks the host once, and concurrent callers share that one ask. Later calls return the current status.
  - `add`: enforces 20 pending per project and 60 for all `guest.` IDs. Re-adding an existing ID replaces it and isn't counted twice.
  - `remove(ids:projectID:)` acts only inside the project's namespace.
  - `removeAll(projectID:)` and `pending(projectID:)`.
- Failing test first: `GuestNotificationSchedulerTests`, with a `FakeGuestNotificationCenter`.
  - Cap errors at the 21st and the 61st request.
  - Re-adding an existing ID doesn't count toward the cap.
  - A remove can't reach another project's notifications.
  - `removeAll` leaves other projects and the host's own s15 notifications alone.
  - One authorization prompt for N concurrent asks.

**4. Reply wait in the guest C core (testable on macOS)**
- Files:
  - `EditRunKit/Sources/GuestCapture/notify_reply.c` and `include/osw_notify_reply.h`.
  - `int osw_notify_await_reply(dir, token, timeout_ms, now_ms_fn, sleep_ms_fn, out_buf, cap)` polls `notify-<token>.reply`. It opens the file with `O_NOFOLLOW`, accepts only regular files of at most 1 KB, and returns the length or `OSW_NOTIFY_TIMEOUT`. Default timeout: 10 000 ms.
- Failing test first: `GuestNotifyReplyTests`, using an injected fake clock and sleep, with no real waiting.
  - A reply at 9 999 ms is returned.
  - No reply by 10 000 ms is a timeout, which the hook maps to `.denied` or an error.
  - Symlinked and oversized replies are refused.

**5. Host channel: scan, handle, reply**
- Files:
  - `EditRunKit/Sources/EditRunKit/Runtime/GuestNotifyChannel.swift`: a `@MainActor` class shaped like `OnDemandShot`. It takes the capture directory, projectID, scheduler and `isAlive`, and exposes `scan() async`.
  - `ConfinedFile.writeAtomically(under:path:data:)`: writes a temp file with `O_CREAT|O_EXCL|O_NOFOLLOW`, then calls `renameat`. It refuses if the target already exists.
- What `scan` does:
  - It considers only names matching `notify-<UUID>.json` exactly, at most 64 entries per scan, and handles each token once.
  - It reads each request through `ConfinedFile.read(maxBytes: 16_384)`, dispatches it to the scheduler, writes the reply, and removes the request with `removeRegular`.
- Failing test first: `GuestNotifyChannelTests` (temp folder plus the fake scheduler) and new cases in `ConfinedFileTests`.
  - A valid add gets an ok reply and is scheduled.
  - An unsupported request gets an error reply and nothing is scheduled.
  - An oversized request gets an error reply.
  - A symlinked request is ignored.
  - A reply planted before the request isn't overwritten, and that request is dropped.
  - Malformed names are ignored.
  - The same token is never handled twice.

**6. Host wiring: launcher and live adapter**
- Files:
  - New `host/Sources/Background/LiveGuestNotifications.swift`: `LiveGuestNotificationCenter: GuestNotificationCenter`, which maps a Plan to `UNMutableNotificationContent` and either `UNTimeIntervalNotificationTrigger` or `UNCalendarNotificationTrigger`.
  - `RuntimeServices.swift`: builds one shared scheduler. It is injected into GuestLauncher, ProjectDeletion and the sheet.
  - `GuestLauncher.swift`: when a launch's capture directory is known, it starts a `GuestNotifyChannel`. The channel is woken by `notify_register_dispatch("osw.notify.<runId>")` and by a vnode `DispatchSource` on the folder, the same pattern as `StubShotResponder`. It is torn down on guest exit or relaunch, and starts with one `scan()` to catch requests written early.
- Test: no new unit test, because this is wiring. Verified by the step 13 e2e.

**7. Notification delegate: foreground banner and tap route**
- Files:
  - `GuestNotify/GuestNotificationPresentation.swift`, a pure function: userInfo with `guestProject` gives `[.banner, .list, .sound]`, anything else gives `[]`.
  - `host/Sources/Background/LiveBackgroundAdapters.swift:117-124`: `willPresent` uses that function.
  - `host/Sources/App.swift:22`: create `runLinks` before the delegate and route `{ router.handle($0) || runLinks.handle($0) }`. Today the delegate sends only to `AgentDeepLinkRouter`, so a guest's `appwright://run/<id>` would be dropped.
- Failing test first: `GuestNotificationPresentationTests`. Agent notifications must still get `[]`.
- Verify: the step 13 e2e tap leg, plus `scripts/sim-run-link-e2e.sh` still passing. Cold start reuses RunLinkRouter's existing wait-for-ready (s20).

**8. Guest hook (P-12)**
- Files:
  - New `host/GuestNotify/GuestNotify.{h,m}` with `void osw_notify_install(const char *dir, const char *runId)`. It swizzles `requestAuthorizationWithOptions:completionHandler:`, `getNotificationSettingsWithCompletionHandler:`, `addNotificationRequest:withCompletionHandler:`, `removePendingNotificationRequestsWithIdentifiers:` and `removeAllPendingNotificationRequests`. Swift's `async` forms bridge to these selectors, so they are covered too.
  - `host/project.yml`: add `GuestNotify` to LiveContainerShared's sources and header search paths, next to GuestShot.
  - `vendor/LiveContainer/LiveContainer/LCBootstrap.m`: `#include "GuestNotify.h"`. In the `oswRunUUID` block, right after `osw_shot_listen` (around :631), call `osw_notify_install(captureDir, runId)` once.
- How each hook behaves:
  - `add` inspects the content first. Attachments, a non-default sound, a categoryIdentifier, a `UNLocationNotificationTrigger` or any other trigger class fail the completion with an `NSError` (domain `Appwright.Notifications`) that names the feature. Nothing is written.
  - Otherwise the hook writes the request atomically (tmp file, then rename), posts `osw.notify.<runId>`, and calls `osw_notify_await_reply` on a background queue, then calls the completion.
  - Authorize and settings map a timeout to `.denied`. Add maps it to an error.
  - Settings calls the original method, then sets the returned object's `authorizationStatus` (and alert/sound settings) through KVC on the ivar.
  - The original `add` and `remove` are never called.
  - DEBUG-only `osw_notify_set_reply_timeout_ms`.
- Verified in the simulator: a DEBUG `-notify-hook-probe` launch (`host/Sources/NotifyHookProbe.swift` and `scripts/sim-notify-hook-probe.sh`).
  - The probe installs the hook in a throwaway app process on a scratch folder. A probe responder answers the replies.
  - It calls each API in both completion and `async` form, plus one unanswered call with a 200 ms timeout.
  - It writes `probe.json`, then `exit(0)`, so a swizzled center never outlives the probe.
  - The script asserts four things:
    - every request file validates against the step 1 fixtures, using `GuestNotifyRequest.decode`, which the probe runs on its own output;
    - unsupported cases got errors and wrote no file;
    - the timeout gave `.denied`;
    - the process's own `pendingNotificationRequests()` stayed empty, proving the originals weren't reached.

**9. PATCHES.md**
- Edit `vendor/LiveContainer/PATCHES.md`:
  - Add a P-12 row: `LiveContainer/LCBootstrap.m`, guest notifications, a link to the spec, and what the hunk does: one call in the P-09 `oswRunUUID` block after the P-10 listen.
  - Add `host/GuestNotify/` to "Our files". It covers the swizzles, the request and reply format, the timeouts, and the fact that this direction is guest to host, unlike P-10.
  - Note that it depends on P-09 and P-10, that the `--check` list doesn't change (LCBootstrap.m is already patched), and that P-11 is reserved for the UI-driving patch.
- Verify: `scripts/vendor-lc.sh --check` is clean.

**10. Frameworks list and prompt**
- Files: `GuestFrameworks.swift:8-15` adds `"UserNotifications"` to `available`, with annotation `"local only"`. `unavailable` keeps "push notifications". `AgentPrompt.swift` gets the spec's prompt line plus: "In an exported app, set a UNUserNotificationCenterDelegate if the app must handle taps itself."
- Failing test first: `AgentPromptTests`.
  - The prompt contains "UserNotifications (local only)" and the new line.
  - The prompt still says push is unavailable.

**11. Notifications sheet and -ui-demo scenes**
- Files:
  - `GuestNotify/GuestNotificationList.swift`: pure row mapping (title or body fallback, next fire date, a "Repeats" flag), sorted by next fire date.
  - New `host/Sources/UI/GuestNotificationsSheet.swift`:
    - a List of rows;
    - a destructive Remove All with a confirmation dialog;
    - an empty state built from `ContentUnavailableView` ("No Scheduled Notifications").
  - `ProjectView.swift:193` ⋯ menu: `Button("Notifications", systemImage: "bell")`.
  - `UIDemo.swift` and a new `UIDemo+Notifications.swift`: scenes `notifications-empty` and `notifications-list`, using the fake center.
  - `scripts/sim-notifications-screens.sh` captures light, dark and AX5 to `work/dist/screens/`.
- Failing test first: `GuestNotificationListTests`, covering ordering, fallback title, and the repeating label.
- Verify: post the screens to Evan, and check them against the HIG (Dynamic Type at AX5, nothing truncated).

**12. Cleanup on project delete**
- Files: `host/Sources/Runtime/ProjectDeletion.swift`. After `store.delete` succeeds, call `await scheduler.removeAll(projectID:)` as best effort: it is logged and never blocks the delete.
- Test: the logic is covered by step 3. The delete itself is covered by the step 13 e2e.

**13. Simulator e2e: stub guest to pending requests**
- Files:
  - `StubLaunchScript.swift` gets `notifyRequests: [Data]`.
  - New `host/Sources/Runtime/StubNotifyClient.swift`: the stub guest writes `notify-<UUID>.json`, posts `osw.notify.<runId>` and collects replies, like the real hook.
  - New `host/Sources/NotifyE2E.swift` for `-notify-e2e`, plus `scripts/sim-notify-e2e.sh`.
- The scenario's injected authorization client returns `.authorized`, so no system alert appears. The real `UNUserNotificationCenter` handles add, pending and remove.
- Scenario steps:
  1. authorize, and expect an authorized reply;
  2. add a 5 s interval and a repeating calendar notification;
  3. add an attachment case and expect an error reply;
  4. add a 21st and expect a cap error;
  5. remove one;
  6. take a sheet-model snapshot;
  7. feed a pending item's userInfo through the delegate's route, and expect the RunLinkRouter outcome `.launch`;
  8. delete the project.
- It writes `notify-e2e.json` and `DONE`.
- Debug query: a DEBUG `-dump-guest-notifications` launch writes `Documents/notify-dump.json` with `pendingNotificationRequests()`: ids, userInfo and trigger kind. The script runs it in a fresh launch twice, mid-scenario (via a pause marker file) and after the delete, so pending state is read from outside the scenario.
- Asserted from the dump:
  - the `guest.<pid>.` IDs;
  - `deepLink`;
  - `guestProject`;
  - the trigger types;
  - an empty dump after the delete.

**14. Agent e2e: reminder app**
- Files:
  - `sim-frameworks-e2e.sh` and its scenario: add a UserNotifications one-file guest, built through the real BuildService and launched in the stub runtime.
  - The `-agent-e2e` ScriptedBackend: add a `reminder` transcript in which the agent writes an app that requests authorization and schedules a 5 s `UNTimeIntervalNotificationTrigger`. The script checks that it builds.
- The stub runtime doesn't execute guest code, so the actual scheduling is a device check.

**15. Integration gate**
- Run the full EditRunKit suite under `heavy` (background).
- Run `scripts/build-host.sh`, then steps 8, 11, 13 and 14's scripts, plus `sim-run-link-e2e.sh` and `sim-screenshot-e2e.sh`. The last two are regression checks for the shared capture folder.
- Review with `review.security`, because untrusted guest input reaches host scheduling. Bar: P0/P1, plus anything a guest can realistically do (spoofing other projects, exceeding the caps, link and symlink tricks, flooding). If it stalls, fall back to an Opus review, per memory.
- Build the device IPA with `scripts/build-device-ipa.sh`, without an outer `heavy`. Add the spec's three device checks to the retest list.

## Device-only unknowns (flagged, not blocking)
- **`UNUserNotificationCenter.current()` in LiveProcess.** It may raise in an extension that has no registered bundle, before any swizzled method runs. If it does, `+currentNotificationCenter` must also be hooked to return a stand-in. That deviates from the spec and needs Evan's call.
- **`osw.notify.*` across the sandbox.** Whether the Darwin notification crosses from the extension to the host is unproven. The host's vnode watch on the guest folder is the fallback, and that folder is under the host's own container.
- **KVC on `UNNotificationSettings`.** It's unknown whether setting `authorizationStatus` through KVC works on the device OS. If not, settings returns the host status through a stand-in subclass.
- **Banner over a running guest.** Whether `willPresent` shows a banner while the guest's scene is frontmost, since Appwright is the foreground app.
- **Delivery and tap on device.** Delivery when Appwright is suspended or killed, and the cold-start tap, need a device.
- **Exported IPA.** Confirm the export contains no LiveContainerShared hook. The SideStore repeat in device check 3 covers this.

## Risks/open questions
1. If `current()` raises in LiveProcess (first unknown above), the spec's four-method scope is too narrow, and the fix needs Evan's approval.
2. The sim e2e skips the real authorization prompt (injected `.authorized`). The first real prompt is only exercised on device.
3. The hook-probe (step 8) runs inside the app process, so it can't prove LiveProcess-specific behaviour.
4. Spec says "pending" only. Delivered guest notifications stay in Notification Center after a delete, and tapping one shows RunLink's "unknown" outcome.
5. If a crash interrupts a delete, its notifications are orphaned. A sweep at startup would remove them; that's proposed as a follow-up, not part of this plan.
6. The 10 s add-reply wait blocks the guest's completion handler while Appwright's own permission prompt is up. A slow user could hit the timeout and get `.denied` despite allowing.
7. Is `.list` in the foreground presentation options acceptable alongside the banner the spec asks for?

## Resolved (orchestrator)
- Risk 1: if `UNUserNotificationCenter.current()` raises in LiveProcess, also hook `+currentNotificationCenter` to return a stand-in. Approved as an implementation detail; behaviour still matches the spec.
- Risk 6: the authorize reply wait is 60 s (a user may be reading the permission prompt); settings/add/remove keep 10 s. Deliberate deviation from the spec's single 10 s.
- `.list` alongside `.banner` in foreground: accepted.
- Risks 4–5 (delivered notifications after delete, orphan sweep): accepted; propose a startup sweep as a follow-up.
- Branch: use the dispatch worktree's branch, not `feat/guest-notifications`.
