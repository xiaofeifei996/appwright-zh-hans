// ondeviceswift P-11: the guest's main-thread watchdog and memory peak. Plain C so the macOS probe tests run it.
#ifndef OSW_WATCH_H
#define OSW_WATCH_H

#ifdef __cplusplus
extern "C" {
#endif

/// How often the watchdog pings the main queue and samples memory.
#define OSW_WATCH_TICK_MS 250
/// A main queue that doesn't answer for this long is a hang.
#define OSW_WATCH_HANG_MS 2000
#define OSW_WATCH_MAX_HANGS 8
#define OSW_WATCH_MAX_FRAMES 32
/// The most bytes `hangs.txt` holds.
#define OSW_WATCH_HANGS_LIMIT (16 * 1024)

/// Starts watching from the main thread (returns -1 anywhere else, or when `dir` is unusable; 0 on success). A
/// started watch is stopped first, so a later call re-points it at another folder.
///
/// A background thread pings the main queue every 250 ms. When a ping goes unanswered for 2 s it suspends the main
/// thread just long enough to copy its frame-pointer chain (no locks, no allocation while it is suspended), resumes
/// it and symbolicates. `dir/hangs.txt` is rewritten atomically as `hang <ms>[ ongoing]` records, each followed by its
/// frames, at most 8 records and 16 KB; an ongoing hang's length is refreshed about once a second until it ends.
/// Each tick also samples `phys_footprint`; `dir/memory.txt` (`baseline <bytes>\npeak <bytes>\n`) is rewritten
/// atomically, at most once a second, when the peak rises.
int osw_watch_start(const char *dir);

/// Stops the watch, writing any pending memory peak first. Safe to call when nothing is watched.
void osw_watch_stop(void);

#ifdef __cplusplus
}
#endif

#endif
