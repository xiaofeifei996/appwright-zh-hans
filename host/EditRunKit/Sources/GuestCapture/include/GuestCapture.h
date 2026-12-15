// Guest-side crash capture: redirects stdout/stderr into a capped log file and records fatal signals and
// uncaught exceptions to a crash record. Plain C so it runs inside the guest bootstrap and under macOS tests.
#ifndef GUEST_CAPTURE_H
#define GUEST_CAPTURE_H

// SwiftPM uses this header as the module's umbrella, so the P-11 and P-12 cores are reachable from Swift through it.
#include "osw_resolve.h"
#include "osw_watch.h"
#include "osw_logfilter.h"
#include "osw_notify_reply.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Cap on the captured log, in bytes. Past it, a truncation marker is written once and output is discarded.
#define OSW_CAPTURE_LOG_LIMIT (1024 * 1024)
#define OSW_CAPTURE_MAX_FRAMES 64

/// Creates `dir`, opens `output.log` and `crash.txt` inside it, redirects fd 1 and 2 into the log through a pipe,
/// and installs handlers for SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT and SIGFPE. Returns 0 on success.
/// The handlers record the crash, restore the default action and re-raise, so the process still dies normally.
int osw_capture_install(const char *dir);

/// Appends an exception record (name, reason, call stack lines) to `crash.txt`. Call from normal context.
void osw_capture_record_exception(const char *name, const char *reason, const char *const *frames, int frame_count);

#ifdef __cplusplus
}
#endif

#endif
