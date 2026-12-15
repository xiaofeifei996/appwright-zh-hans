// ondeviceswift P-11: the guest's Logger entries, hangs and memory peak for the agent's `run` result. Compiled into
// LiveContainerShared (host/project.yml) and called from the P-11 hunk in LCBootstrap.m; the simulator stub guest
// calls it too.
#ifndef GuestDiag_h
#define GuestDiag_h

#ifdef __cplusplus
extern "C" {
#endif

/// Main thread. Copies the process's Logger/os_log entries (`OSLogStore`, current process, polled every 0.5 s on a
/// utility queue; `com.apple.*`, the host's and LiveContainer's subsystems and NSLog lines dropped, see
/// `osw_log_entry_kept`) into `<dir>/oslog.txt` as `HH:mm:ss.SSS <level> [subsystem/category] message`, one line each,
/// capped at 64 KB with a marker. When the store can't be opened the file holds one `oslog unavailable: <reason>` line.
/// Also starts the main-thread watchdog and memory peak (`osw_watch_start`). A second call re-points everything at
/// the new folder. A null or empty `dir` does nothing.
void osw_diag_start(const char *dir);

/// Stops polling and the watchdog. Safe when nothing was started.
void osw_diag_stop(void);

#ifdef __cplusplus
}
#endif

#endif
