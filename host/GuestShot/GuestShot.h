// ondeviceswift P-10: the guest captures its own screen for the agent's `run` tool.
//
// The scene is composited out of process, so the host can't read the guest's pixels; the guest draws its own key
// window instead. Compiled into LiveContainerShared (host/project.yml) and called from LCBootstrap.m.
#ifndef GuestShot_h
#define GuestShot_h

#ifdef __cplusplus
extern "C" {
#endif

/// Schedules one capture `delaySeconds` from now on the main queue. After it, `dir` holds `tree.txt` and `shot.png`
/// (the PNG is renamed into place last, so its presence means both files are complete). A negative, NaN or
/// beyond-30-seconds delay, or a null/empty `dir`, schedules nothing. Never throws or crashes the guest: with no
/// window to draw, nothing is written.
void osw_shot_schedule(const char *dir, double delaySeconds);

/// On-demand captures (the run bar's screenshot button). Starts listening in `dir` (the guest's capture folder) for a
/// request `req-<uuid>` (the host creates it, with a fresh random token per tap) and answers each token once with
/// `req-<uuid>.png`, renamed into place when complete. Two triggers, both optional and either enough: the Darwin
/// notification `osw.shot.<runId>` and a vnode watch on `dir`. Both only queue a scan on a background queue, which
/// looks at no more than 64 entries, claims at most one new request and has the main queue answer it before scanning
/// again, so the folder's own churn (the guest's log writes) never costs the main thread more than that one capture.
/// A null or empty `dir` or `runId` listens for nothing. Call once, from the P-10 hunk in LCBootstrap.
/// P-11: the same scan also answers `req-<uuid>.act` (the agent's `run` steps) through `osw_act_handle` (GuestAct.h),
/// sharing the claim set and its cap; the next scan waits until that sequence is done.
void osw_shot_listen(const char *dir, const char *runId);

/// Captures the key window into `<dir>/req-<token>.png` now (call it on the main queue), with the same size limits as
/// `osw_shot_schedule`. Does nothing when `osw_shot_listen` hasn't been given a folder, when `token` isn't a UUID string,
/// when there is no window to draw, or when that token is already answered.
void osw_shot_now(const char *token);

#ifdef __cplusplus
}
#endif

#endif
