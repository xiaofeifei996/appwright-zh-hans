// ondeviceswift P-11: which Logger/os_log entries the guest copies into `oslog.txt` (GuestDiag.m). Plain C so the
// macOS tests check the same rule.
#ifndef OSW_LOGFILTER_H
#define OSW_LOGFILTER_H

#ifdef __cplusplus
extern "C" {
#endif

/// 1 when an entry belongs to the guest app: never `com.apple.*`, never the exact subsystems of Appwright and
/// LiveContainer (which share the process), and never an `NSLog` line (no subsystem, sent by Foundation), which
/// already reaches `output.log` through stderr. Any other subsystem, including one under the guest's own bundle ID,
/// is kept. NULL counts as empty.
int osw_log_entry_kept(const char *subsystem, const char *sender);

#ifdef __cplusplus
}
#endif

#endif
