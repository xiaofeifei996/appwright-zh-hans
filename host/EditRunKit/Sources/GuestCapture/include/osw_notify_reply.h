// ondeviceswift P-12: the guest side of the notification channel (host/GuestNotify/GuestNotify.m). Plain C so the
// macOS tests run it on a fake clock.
//
// The guest writes `<dir>/notify-<token>.json` (whole, via a hidden temporary name and an exclusive rename) and the
// host answers with `<dir>/notify-<token>.reply`. `token` must be a canonical UUID string, so it can't carry a path.
#ifndef OSW_NOTIFY_REPLY_H
#define OSW_NOTIFY_REPLY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// No reply arrived inside the window.
#define OSW_NOTIFY_TIMEOUT (-1)
/// The token isn't a UUID, or what sits at the reply's name isn't a regular file of 1-1024 bytes (a link, a folder,
/// a FIFO, too large): it is never read.
#define OSW_NOTIFY_REFUSED (-2)
#define OSW_NOTIFY_REPLY_MAX 1024
#define OSW_NOTIFY_REQUEST_MAX (16 * 1024)
/// settings, add and remove wait this long for the host.
#define OSW_NOTIFY_DEFAULT_TIMEOUT_MS 10000
/// authorize waits longer: the user may be reading Appwright's own permission prompt.
#define OSW_NOTIFY_AUTHORIZE_TIMEOUT_MS 60000
#define OSW_NOTIFY_POLL_MS 20

typedef uint64_t (*osw_notify_now_ms_fn)(void *context);
typedef void (*osw_notify_sleep_ms_fn)(void *context, uint32_t ms);

/// Polls for the reply every 20 ms until `timeout_ms` has passed (one last look at the deadline). On success copies
/// it into `out` (which must hold `cap` bytes, at least the reply's length), removes the reply file and returns its
/// length; otherwise `OSW_NOTIFY_TIMEOUT` or `OSW_NOTIFY_REFUSED`. `now_ms`/`sleep_ms` may be NULL for the real
/// monotonic clock and `usleep`; tests pass a fake pair and `context`.
int osw_notify_await_reply(const char *dir, const char *token, uint32_t timeout_ms, osw_notify_now_ms_fn now_ms,
                           osw_notify_sleep_ms_fn sleep_ms, void *context, char *out, size_t cap);

/// Writes `bytes` as `<dir>/notify-<token>.json`, whole or not at all, never replacing anything already there.
/// 0 on success; -1 for a bad token, an empty or oversized (> 16 KB) request, or any I/O failure.
int osw_notify_write_request(const char *dir, const char *token, const char *bytes, size_t length);

/// 1 when `token` is a canonical UUID string (36 characters, hex digits and dashes in the 8-4-4-4-12 shape).
int osw_notify_token_ok(const char *token);

#ifdef __cplusplus
}
#endif

#endif
