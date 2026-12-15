# Local notifications in built apps

Owner: Evan. Created 2026-12-07. From the gap review, Evan picked "6 Local notifications".

## Today (explore pass)
- There is no guest-notification handling. A guest's `UNUserNotificationCenter` call reaches usernoted as the LiveProcess extension. It most likely fails silently or is denied, which needs a device check.
- `UserNotifications` is in the SDK slice, but it is on neither the framework allow list nor the refuse list, so the prompt says nothing about it.
- The host already posts its own notifications (s15 `LiveNotifier`, delegate in `App.swift`). The delegate routes `userInfo["deepLink"]`, and `appwright://run/<projectID>` launches a built app (s20).

## Design
The agent writes ordinary UserNotifications code. Inside Appwright, the guest's calls are forwarded to the host, which schedules them under Appwright's own permission. An exported IPA runs the same code natively.

1. **Guest hook (P-12, in LiveProcess).** Four `UNUserNotificationCenter` methods are swizzled:
   - `requestAuthorization(options:completionHandler:)`;
   - `getNotificationSettings`;
   - `add(_:withCompletionHandler:)`;
   - `removePendingNotificationRequests(withIdentifiers:)` / `removeAllPendingNotificationRequests`.

   Each one writes a small JSON request into the run's capture folder, `notify-<token>.json`, and posts `osw.notify.<runId>`. Only these fields are taken:
   - identifier, title, subtitle, body, sound (default only), badge;
   - the trigger: time interval with repeats, or calendar date components with repeats.

   Attachments, custom sounds, categories and actions, and location triggers return an error to the guest's completion handler.
2. **Host side.** While a guest runs, the host watches the capture folder: the Darwin notification plus a vnode source, as with the screenshot channel. It reads each request through ConfinedFile, size-capped at 16 KB.
   - **Authorization:** the host requests its own notification authorization the first time any guest asks. It answers the guest with the real status by writing `notify-<token>.reply`; the guest hook waits up to 10 s, then reports `.denied`.
   - **Scheduling:** the identifier is namespaced as `guest.<projectID>.<id>`. `userInfo` gets `deepLink: appwright://run/<projectID>` and `guestProject: <projectID>`.
   - **Caps:** at most 20 pending per project and 60 in total, leaving room under iOS's 64. Beyond the cap, the guest gets an error.
   - **Lifetime:** pending guest notifications are removed when their project is deleted.
   - **Tapping one:** the existing delegate's deep-link route opens the app, whether Appwright is cold, in the background, or showing another project.
   - **Not delivered:** guest `UNUserNotificationCenterDelegate` callbacks (willPresent, didReceive), because the guest isn't running when the notification fires. While Appwright is in the foreground, a guest notification is shown as a banner.
3. **Exported IPA.** Nothing changes. There are no hooks outside LiveContainer, and the real API works. The prompt tells the agent to set a `UNUserNotificationCenterDelegate` if the app needs to handle taps itself.
4. **Frameworks and prompt.**
   - `GuestFrameworks.available` gains "UserNotifications (local only)".
   - New prompt line: "Local notifications work: request authorization, then schedule with time-interval or calendar triggers. No custom sounds, attachments, actions or location triggers. Inside Appwright, tapping a notification reopens the app."
   - Push stays refused.
5. **Settings.** Project ⋯ → **Notifications** lists the pending guest notifications for that app, with **Remove All**.

## Out of scope
- Push notifications.
- Notification actions and categories.
- Attachments and custom sounds.
- Location triggers.
- Delivering to the guest's own delegate.
- Badges on the Appwright icon per app (a badge maps to Appwright's icon, capped at 0 or 1).

## Verification
- **Unit tests:**
  - request decoding and validation: unsupported fields rejected, the size cap;
  - trigger mapping;
  - identifier namespacing;
  - the per-project and total caps;
  - the authorization reply timeout, with an injected clock;
  - cleanup on project delete;
  - the deep-link userInfo;
  - the prompt line and the framework list.
- **Simulator:**
  - the stub guest fires the hook path, and the host schedules the notification. The e2e checks the pending requests through a debug query;
  - the scripted agent e2e builds a reminder app that schedules a 5 s notification;
  - `-ui-demo` Notifications sheet, in light, dark and AX5.
- **Device (Evan):**
  1. Ask for "a reminder app that pings me in 1 minute". Allow notifications.
  2. Leave the app. The notification arrives, and tapping it opens the app.
  3. Export the app to SideStore, then repeat steps 1–2 in the standalone app.
