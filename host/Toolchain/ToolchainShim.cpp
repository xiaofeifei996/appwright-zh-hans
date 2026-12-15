// In-process bridge: swift::performFrontend and lld::lldMain (Mach-O only).
#include "ToolchainShim.h"

#include "lld/Common/Driver.h"
#include "swift/Basic/InitializeSwiftModules.h"
#include "swift/FrontendTool/FrontendTool.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/raw_ostream.h"

#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mutex>
#include <pthread.h>
#include <string>
#include <unistd.h>
#include <vector>

LLD_HAS_DRIVER(macho)

namespace {

constexpr size_t kToolStackBytes = 32u << 20;
constexpr int kSetupError = 127;
constexpr int kLinkerExhausted = 126;

// lld's lldMain reports whether it may be called again in this process; once it says no
// (it holds process-global state), otc_link refuses instead of risking a crash.
// INFORMATIONAL for now: lldMain only reports false when a fatal error is caught by a
// CrashRecoveryContext, which we don't enable, so this flag stays true today. It becomes
// a real guard only if crash recovery is turned on.
std::atomic<bool> gLinkCanRunAgain{true};

// The fd of the log for the call in flight; read by the fatal/exit hooks.
int gLogFd = -1;

void writeLog(const char *msg) {
  if (gLogFd < 0)
    return;
  (void)!write(gLogFd, msg, strlen(msg));
  fsync(gLogFd);
}

void fatalHandler(void *, const char *reason, bool) {
  writeLog("\n[otc] LLVM fatal error: ");
  writeLog(reason);
  writeLog("\n");
}

void exitHook() { writeLog("\n[otc] process exiting during a toolchain call\n"); }

void installHooksOnce() {
  static std::once_flag once;
  std::call_once(once, [] {
    llvm::install_fatal_error_handler(fatalHandler, nullptr);
    std::atexit(exitHook);
  });
}

std::string executablePath() {
  uint32_t size = 0;
  _NSGetExecutablePath(nullptr, &size);
  std::string path(size, '\0');
  if (_NSGetExecutablePath(path.data(), &size) != 0)
    return "swift-frontend";
  path.resize(strlen(path.c_str()));
  return path;
}

using ToolFn = int (*)(llvm::ArrayRef<const char *>);

struct ToolCall {
  ToolFn fn;
  std::vector<const char *> args;
  int rc;
};

void *trampoline(void *p) {
  auto *call = static_cast<ToolCall *>(p);
  call->rc = call->fn(call->args);
  return nullptr;
}

int frontendMain(llvm::ArrayRef<const char *> args) {
  // swift-frontend's run_driver does this before performFrontend: registers
  // the Swift-implemented (SwiftCompilerSources) SIL passes and bridging.
  static std::once_flag swiftModulesOnce;
  std::call_once(swiftModulesOnce, [] { initializeSwiftModules(); });
  static const std::string argv0 = executablePath();
  return swift::performFrontend(args, argv0.c_str(),
                                reinterpret_cast<void *>(&frontendMain));
}

int linkMain(llvm::ArrayRef<const char *> args) {
  std::vector<const char *> full{"ld64.lld"};
  full.insert(full.end(), args.begin(), args.end());
  lld::Result r = lld::lldMain(full, llvm::outs(), llvm::errs(),
                               {{lld::Darwin, &lld::macho::link}});
  gLinkCanRunAgain.store(r.canRunAgain);
  return r.retCode;
}

// Redirects fd 1/2 to logPath, runs fn on a big-stack thread, restores fds.
int runTool(ToolFn fn, int argc, const char *const *argv, const char *logPath) {
  installHooksOnce();
  int logFd = open(logPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (logFd < 0)
    return kSetupError;

  fflush(stdout);
  fflush(stderr);
  int savedOut = dup(STDOUT_FILENO), savedErr = dup(STDERR_FILENO);
  dup2(logFd, STDOUT_FILENO);
  dup2(logFd, STDERR_FILENO);
  gLogFd = logFd;

  ToolCall call{fn, std::vector<const char *>(argv, argv + argc), kSetupError};
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, kToolStackBytes);
  pthread_t thread;
  int err = pthread_create(&thread, &attr, trampoline, &call);
  pthread_attr_destroy(&attr);
  if (err == 0)
    pthread_join(thread, nullptr);
  else
    writeLog("[otc] pthread_create failed\n");

  llvm::outs().flush();
  llvm::errs().flush();
  fflush(stdout);
  fflush(stderr);
  fsync(logFd);
  gLogFd = -1;
  dup2(savedOut, STDOUT_FILENO);
  dup2(savedErr, STDERR_FILENO);
  close(savedOut);
  close(savedErr);
  close(logFd);
  return call.rc;
}

} // namespace

extern "C" int otc_frontend(int argc, const char *const *argv,
                            const char *logPath) {
  return runTool(frontendMain, argc, argv, logPath);
}

extern "C" int otc_link(int argc, const char *const *argv,
                        const char *logPath) {
  if (!gLinkCanRunAgain.load())
    return kLinkerExhausted;
  return runTool(linkMain, argc, argv, logPath);
}

extern "C" int otc_link_can_run_again(void) {
  return gLinkCanRunAgain.load() ? 1 : 0;
}
