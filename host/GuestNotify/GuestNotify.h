// ondeviceswift P-12: a built app's local notifications, forwarded to Appwright.
//
// Inside LiveContainer the guest's UNUserNotificationCenter is the LiveProcess extension's, which iOS doesn't deliver
// for. The hook swizzles the guest's calls and forwards them to the host, which schedules the notification under
// Appwright's own permission and identifier namespace (EditRunKit GuestNotify/). Unlike P-10 (host → guest), this
// channel runs guest → host: the guest writes `notify-<uuid>.json` into its capture folder, posts the Darwin
// notification `osw.notify.<runId>` (the host also watches the folder) and waits for `notify-<uuid>.reply`
// (osw_notify_reply.h). Each request carries `seq`, taken on the caller's thread in call order, and the files are
// written one at a time; the host serves them in `seq` order (EditRunKit GuestNotifyChannel). Compiled into LiveContainerShared (host/project.yml) and called from LCBootstrap.m.
//
// Hooked: requestAuthorizationWithOptions:completionHandler: (waits up to 60 s: the user may be reading Appwright's
// prompt), getNotificationSettingsWithCompletionHandler:, addNotificationRequest:withCompletionHandler:,
// removePendingNotificationRequestsWithIdentifiers: and removeAllPendingNotificationRequests (10 s each). Swift's
// `async` forms bridge to these selectors. The originals of add and the removes are never called. An add with
// attachments, a non-default sound, a category, a location or any other trigger class (a nil trigger included)
// fails its completion with an NSError in `OSWNotifyErrorDomain` and writes nothing. A timeout reads as denied
// (authorize, settings) or an error (add). If `+currentNotificationCenter` raises in the extension, a stand-in
// center is returned so the hooked calls still reach the host.
#ifndef GuestNotify_h
#define GuestNotify_h

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The error domain of a refused or failed guest notification call.
extern const char *const OSWNotifyErrorDomain;

/// Installs the hooks once, pointed at `dir` (the guest's capture folder) and `runId` (a UUID string). A null or
/// empty argument, or a second call, does nothing.
void osw_notify_install(const char *dir, const char *runId);

#ifdef DEBUG
/// Probe only: replaces every reply timeout (0 restores the defaults).
void osw_notify_set_reply_timeout_ms(uint32_t timeoutMs);
/// Probe only: the stand-in center `+currentNotificationCenter` returns when the original raises (made on first use).
void *osw_notify_debug_stand_in(void);
#endif

#ifdef __cplusplus
}
#endif

#endif
