// C API over the in-process Swift frontend and lld Mach-O linker.
// Each call runs on a dedicated 32 MB-stack pthread with fd 1/2 redirected
// (appending) to logPath, and returns the tool's exit code (127: setup error;
// otc_link: 126 once lld reported it cannot run again in this process).
#ifndef ONDEVICE_TOOLCHAIN_SHIM_H
#define ONDEVICE_TOOLCHAIN_SHIM_H

#ifdef __cplusplus
extern "C" {
#endif

/// argv: the arguments that follow `swift-frontend -frontend` (e.g. "-c", ...).
int otc_frontend(int argc, const char *const *argv, const char *logPath);

/// argv: ld64-style arguments (no argv[0]); runs lld's Mach-O driver.
int otc_link(int argc, const char *const *argv, const char *logPath);

/// 0 once lld reported (via lldMain's canRunAgain) that it must not be invoked again
/// in this process; otc_link then returns 126 without calling it. 1 until then.
int otc_link_can_run_again(void);

#ifdef __cplusplus
}
#endif

#endif
