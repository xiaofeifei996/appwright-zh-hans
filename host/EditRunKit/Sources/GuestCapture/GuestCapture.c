#include "GuestCapture.h"

#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/ucontext.h>
#include <unistd.h>

#define TRUNCATION_MARKER "\n[output truncated at 1 MB]\n"
#define ALT_STACK_SIZE (64 * 1024)
#define COPY_BUFFER_SIZE 4096
#define PATH_BUFFER_SIZE 1024

static const int kFatalSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE};
#define FATAL_SIGNAL_COUNT ((int)(sizeof(kFatalSignals) / sizeof(kFatalSignals[0])))

static int g_log_fd = -1;
static int g_crash_fd = -1;
static int g_pipe_read = -1;
static int g_installed = 0;
static volatile sig_atomic_t g_in_handler = 0;
// Reserved by atomic add so the reader thread and the crash handler can both append without a lock.
static size_t g_log_bytes = 0;
static int g_marker_written = 0;

// MARK: - Async-signal-safe helpers (write only, no malloc or stdio)

static void write_all(int fd, const char *bytes, size_t length) {
    while (length > 0) {
        ssize_t written = write(fd, bytes, length);
        if (written < 0) {
            if (errno == EINTR) continue;
            return;
        }
        bytes += written;
        length -= (size_t)written;
    }
}

static void write_string(int fd, const char *text) { write_all(fd, text, strlen(text)); }

static void write_unsigned(int fd, unsigned long long value, unsigned base) {
    char digits[32];
    int count = 0;
    do {
        digits[count++] = "0123456789abcdef"[value % base];
        value /= base;
    } while (value > 0 && count < (int)sizeof(digits));
    char out[32];
    for (int i = 0; i < count; i++) out[i] = digits[count - 1 - i];
    write_all(fd, out, (size_t)count);
}

static void write_signed(int fd, long long value) {
    if (value < 0) {
        write_string(fd, "-");
        write_unsigned(fd, (unsigned long long)(-value), 10);
    } else {
        write_unsigned(fd, (unsigned long long)value, 10);
    }
}

static const char *signal_name(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV";
        case SIGBUS: return "SIGBUS";
        case SIGILL: return "SIGILL";
        case SIGTRAP: return "SIGTRAP";
        case SIGABRT: return "SIGABRT";
        case SIGFPE: return "SIGFPE";
        default: return "SIGUNKNOWN";
    }
}

// MARK: - Log capture

/// Appends to output.log within the cap. Past it, writes the marker once and discards.
static void log_append(const char *bytes, size_t length) {
    if (g_log_fd < 0 || length == 0) return;
    size_t used = __atomic_load_n(&g_log_bytes, __ATOMIC_RELAXED);
    size_t room = used >= OSW_CAPTURE_LOG_LIMIT ? 0 : OSW_CAPTURE_LOG_LIMIT - used;
    size_t allowed = length < room ? length : room;
    if (allowed > 0) {
        __atomic_fetch_add(&g_log_bytes, allowed, __ATOMIC_RELAXED);
        write_all(g_log_fd, bytes, allowed);
    }
    if (allowed < length && !__atomic_exchange_n(&g_marker_written, 1, __ATOMIC_RELAXED)) {
        write_string(g_log_fd, TRUNCATION_MARKER);
    }
}

/// Copies whatever is in the pipe into the log without blocking. The read end is non-blocking.
static void drain_pipe(void) {
    char buffer[COPY_BUFFER_SIZE];
    for (;;) {
        ssize_t count = read(g_pipe_read, buffer, sizeof(buffer));
        if (count > 0) { log_append(buffer, (size_t)count); continue; }
        if (count < 0 && errno == EINTR) continue;
        return;
    }
}

static void *reader_main(void *unused) {
    (void)unused;
    pthread_setname_np("osw-capture");
    struct pollfd descriptor = {.fd = g_pipe_read, .events = POLLIN};
    for (;;) {
        int ready = poll(&descriptor, 1, -1);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0) return NULL;
        drain_pipe();
        if (descriptor.revents & (POLLHUP | POLLERR | POLLNVAL)) return NULL;
    }
}

// MARK: - Crash records

static void write_frames_and_end(int fd, void *const *frames, int count) {
    write_string(fd, "frames\n");
    if (count > 0) backtrace_symbols_fd(frames, count, fd);
    write_string(fd, "end\n");
}

// The handler and _sigtramp are the first two frames of a backtrace taken inside the handler.
#define HANDLER_FRAME_COUNT 2

// The interrupted pc and link register, from the signal's saved thread state. Returns how many were stored (0 to 2).
static int interrupted_registers(void *context, void **registers) {
    if (!context) return 0;
    const ucontext_t *uc = (const ucontext_t *)context;
    if (!uc->uc_mcontext) return 0;
#if defined(__arm64__) && defined(__DARWIN_OPAQUE_ARM_THREAD_STATE64)
    registers[0] = (void *)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
    registers[1] = (void *)__darwin_arm_thread_state64_get_lr(uc->uc_mcontext->__ss);
    return 2;
#elif defined(__arm64__)
    registers[0] = (void *)(uintptr_t)uc->uc_mcontext->__ss.__pc;
    registers[1] = (void *)(uintptr_t)uc->uc_mcontext->__ss.__lr;
    return 2;
#elif defined(__x86_64__)
    registers[0] = (void *)(uintptr_t)uc->uc_mcontext->__ss.__rip;
    return 1;
#else
    return 0;
#endif
}

// pc first (the faulting function, which a backtrace taken in the handler can't see), then lr when it isn't already the
// first walked frame (a frameless leaf), then the walked frames without the handler and _sigtramp.
static int merge_frames(void *context, void *const *walked, int walked_count, void **out, int capacity) {
    void *registers[2] = {NULL, NULL};
    int saved = interrupted_registers(context, registers);
    int start = walked_count > HANDLER_FRAME_COUNT ? HANDLER_FRAME_COUNT : 0;
    int count = 0;
    if (saved >= 1 && registers[0] && count < capacity) out[count++] = registers[0];
    if (saved >= 2 && registers[1] && count < capacity && (start >= walked_count || walked[start] != registers[1])) {
        out[count++] = registers[1];
    }
    for (int i = start; i < walked_count && count < capacity; i++) out[count++] = walked[i];
    return count;
}

static void fatal_handler(int sig, siginfo_t *info, void *context) {
    if (g_in_handler) {
        signal(sig, SIG_DFL);
        raise(sig);
        return;
    }
    g_in_handler = 1;
    drain_pipe();
    void *walked[OSW_CAPTURE_MAX_FRAMES];
    int walked_count = backtrace(walked, OSW_CAPTURE_MAX_FRAMES);
    void *frames[OSW_CAPTURE_MAX_FRAMES];
    int count = merge_frames(context, walked, walked_count, frames, OSW_CAPTURE_MAX_FRAMES);
    int fd = g_crash_fd;
    write_string(fd, "osw-crash 1\nkind signal\nsignal ");
    write_signed(fd, sig);
    write_string(fd, " ");
    write_string(fd, signal_name(sig));
    write_string(fd, "\naddr 0x");
    write_unsigned(fd, (unsigned long long)(uintptr_t)(info ? info->si_addr : NULL), 16);
    write_string(fd, "\n");
    write_frames_and_end(fd, frames, count);
    signal(sig, SIG_DFL);
    raise(sig);
}

// One record line's value: backslash, newline and carriage return escaped, so a value can never end its line.
static void write_escaped(int fd, const char *text) {
    for (const char *p = text; *p; p++) {
        if (*p == '\\') write_string(fd, "\\\\");
        else if (*p == '\n') write_string(fd, "\\n");
        else if (*p == '\r') write_string(fd, "\\r");
        else write_all(fd, p, 1);
    }
}

void osw_capture_record_exception(const char *name, const char *reason, const char *const *frames, int frame_count) {
    if (g_crash_fd < 0) return;
    drain_pipe();
    write_string(g_crash_fd, "osw-crash 1\nkind exception\nname ");
    write_escaped(g_crash_fd, name ? name : "NSException");
    write_string(g_crash_fd, "\nreason ");
    write_escaped(g_crash_fd, reason ? reason : "");
    write_string(g_crash_fd, "\nframes\n");
    for (int i = 0; i < frame_count && i < OSW_CAPTURE_MAX_FRAMES; i++) {
        for (const char *p = frames[i] ? frames[i] : ""; *p; p++) {
            write_all(g_crash_fd, *p == '\n' ? " " : p, 1);
        }
        write_string(g_crash_fd, "\n");
    }
    write_string(g_crash_fd, "end\n");
}

// MARK: - Install

static int open_append(const char *dir, const char *name) {
    char path[PATH_BUFFER_SIZE];
    if (snprintf(path, sizeof(path), "%s/%s", dir, name) >= (int)sizeof(path)) return -1;
    return open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
}

static int make_directories(const char *path) {
    char buffer[PATH_BUFFER_SIZE];
    if (strlen(path) >= sizeof(buffer)) return -1;
    strcpy(buffer, path);
    for (char *p = buffer + 1; *p; p++) {
        if (*p != '/') continue;
        *p = '\0';
        if (mkdir(buffer, 0755) != 0 && errno != EEXIST) return -1;
        *p = '/';
    }
    return (mkdir(buffer, 0755) != 0 && errno != EEXIST) ? -1 : 0;
}

static int install_handlers(void) {
    void *stack = malloc(ALT_STACK_SIZE);
    if (!stack) return -1;
    stack_t alt = {.ss_sp = stack, .ss_size = ALT_STACK_SIZE, .ss_flags = 0};
    if (sigaltstack(&alt, NULL) != 0) return -1;
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = fatal_handler;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (int i = 0; i < FATAL_SIGNAL_COUNT; i++) {
        if (sigaction(kFatalSignals[i], &action, NULL) != 0) return -1;
    }
    return 0;
}

int osw_capture_install(const char *dir) {
    if (g_installed || !dir) return -1;
    if (make_directories(dir) != 0) return -1;
    g_log_fd = open_append(dir, "output.log");
    g_crash_fd = open_append(dir, "crash.txt");
    if (g_log_fd < 0 || g_crash_fd < 0) return -1;

    int fds[2];
    if (pipe(fds) != 0) return -1;
    fcntl(fds[0], F_SETFD, FD_CLOEXEC);
    fcntl(fds[1], F_SETFD, FD_CLOEXEC);
    fcntl(fds[0], F_SETFL, fcntl(fds[0], F_GETFL) | O_NONBLOCK);
    g_pipe_read = fds[0];

    fflush(stdout);
    fflush(stderr);
    if (dup2(fds[1], STDOUT_FILENO) < 0 || dup2(fds[1], STDERR_FILENO) < 0) return -1;
    close(fds[1]);
    setvbuf(stdout, NULL, _IOLBF, 0);

    void *warmup[4];
    backtrace(warmup, 4);

    pthread_t reader;
    if (pthread_create(&reader, NULL, reader_main, NULL) != 0) return -1;
    pthread_detach(reader);
    atexit(drain_pipe);
    if (install_handlers() != 0) return -1;
    g_installed = 1;
    return 0;
}
