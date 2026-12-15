// ondeviceswift P-11: see osw_watch.h.
#include "osw_watch.h"
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif

#define NS_PER_MS 1000000ULL
/// An ongoing hang's record and a rising memory peak are rewritten at most this often.
#define REWRITE_INTERVAL_NS (1000 * NS_PER_MS)
#define PATH_CAPACITY 1024
#define FRAMES_TEXT_CAPACITY 4096

static pthread_t g_thread;
static _Atomic int g_running;
static int g_started;
static mach_port_t g_main_thread = MACH_PORT_NULL;
static char g_hangs_path[PATH_CAPACITY];
static char g_memory_path[PATH_CAPACITY];

// Pings carry an id that only ever grows (across restarts too), so a late answer to an old ping can't pass for a new one.
static _Atomic uint64_t g_last_ping_id;
static _Atomic uint64_t g_pong_id;
static _Atomic uint64_t g_pong_at_ns;

// Watchdog-thread state. The hang record buffer holds every finished record, then the ongoing one.
static char g_hangs[OSW_WATCH_HANGS_LIMIT];
static size_t g_hangs_finished_length;
static int g_hang_count;
static char g_frames_text[FRAMES_TEXT_CAPACITY];
static uint64_t g_baseline_bytes, g_peak_bytes, g_written_peak_bytes, g_last_memory_write_ns;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static uintptr_t strip_pointer(uintptr_t value) {
#if __has_feature(ptrauth_calls)
    return (uintptr_t)ptrauth_strip((void *)value, ptrauth_key_return_address);
#else
    return value;
#endif
}

#pragma mark - Files

static void write_atomically(const char *path, const char *bytes, size_t length) {
    char temp[PATH_CAPACITY + 8];
    snprintf(temp, sizeof(temp), "%s.tmp", path);
    int fd = open(temp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return;
    size_t written = 0;
    while (written < length) {
        ssize_t n = write(fd, bytes + written, length - written);
        if (n <= 0) break;
        written += (size_t)n;
    }
    close(fd);
    if (written == length) rename(temp, path); else unlink(temp);
}

#pragma mark - Memory

static uint64_t footprint_bytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

static void write_memory(void) {
    char text[96];
    int length = snprintf(text, sizeof(text), "baseline %llu\npeak %llu\n",
                          (unsigned long long)g_baseline_bytes, (unsigned long long)g_peak_bytes);
    if (length > 0) write_atomically(g_memory_path, text, (size_t)length);
    g_written_peak_bytes = g_peak_bytes;
    g_last_memory_write_ns = now_ns();
}

static void sample_memory(uint64_t now) {
    uint64_t bytes = footprint_bytes();
    if (bytes > g_peak_bytes) g_peak_bytes = bytes;
    if (g_peak_bytes > g_written_peak_bytes && now - g_last_memory_write_ns >= REWRITE_INTERVAL_NS) write_memory();
}

#pragma mark - Main-thread stack

/// Copies the main thread's frames while it is suspended. Between suspend and resume this only makes Mach calls and
/// writes into `frames` (the caller's stack): no locks, no allocation, nothing the suspended thread could be holding.
static int copy_main_frames(uintptr_t *frames, int capacity) {
    if (thread_suspend(g_main_thread) != KERN_SUCCESS) return 0;
    int count = 0;
    uintptr_t pc = 0, fp = 0, lr = 0;
#if defined(__arm64__)
    arm_thread_state64_t state;
    mach_msg_type_number_t state_count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(g_main_thread, ARM_THREAD_STATE64, (thread_state_t)&state, &state_count) == KERN_SUCCESS) {
        pc = (uintptr_t)arm_thread_state64_get_pc(state);
        fp = (uintptr_t)arm_thread_state64_get_fp(state);
        lr = (uintptr_t)arm_thread_state64_get_lr(state);
    }
#elif defined(__x86_64__)
    x86_thread_state64_t state;
    mach_msg_type_number_t state_count = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(g_main_thread, x86_THREAD_STATE64, (thread_state_t)&state, &state_count) == KERN_SUCCESS) {
        pc = (uintptr_t)state.__rip;
        fp = (uintptr_t)state.__rbp;
    }
#endif
    if (pc != 0) frames[count++] = strip_pointer(pc);
    // A frameless leaf (a syscall stub) hasn't pushed a record: its caller is only in lr.
    int lr_slot = -1;
    if (lr != 0 && count < capacity) { lr_slot = count; frames[count++] = strip_pointer(lr); }
    for (int walked = 0; fp != 0 && count < capacity; walked++) {
        uintptr_t record[2] = {0, 0};
        vm_size_t read = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof(record), (vm_address_t)record, &read) != KERN_SUCCESS
            || read != sizeof(record)) break;
        uintptr_t next = record[0], ret = strip_pointer(record[1]);
        if (ret == 0) break;
        // When the leaf did push a record, its saved lr is the first return address: don't list the caller twice.
        if (!(walked == 0 && lr_slot >= 0 && frames[lr_slot] == ret)) frames[count++] = ret;
        if (next <= fp) break;   // the chain only grows toward the stack base
        fp = next;
    }
    thread_resume(g_main_thread);
    return count;
}

/// `<i> <image> 0x<address> <symbol> + <offset>` lines, symbolicated with the main thread running again.
static void symbolicate(const uintptr_t *frames, int count) {
    size_t length = 0;
    g_frames_text[0] = '\0';
    for (int i = 0; i < count && length < sizeof(g_frames_text); i++) {
        Dl_info info;
        memset(&info, 0, sizeof(info));
        // A return address points past the call: look up the call itself.
        uintptr_t lookup = i == 0 ? frames[i] : frames[i] - 1;
        int found = dladdr((const void *)lookup, &info);
        const char *image = found && info.dli_fname ? strrchr(info.dli_fname, '/') : NULL;
        image = image ? image + 1 : (found && info.dli_fname ? info.dli_fname : "???");
        int n;
        if (found && info.dli_sname) {
            n = snprintf(g_frames_text + length, sizeof(g_frames_text) - length, "%d %s 0x%lx %s + %lu\n", i, image,
                         (unsigned long)frames[i], info.dli_sname, (unsigned long)(frames[i] - (uintptr_t)info.dli_saddr));
        } else {
            n = snprintf(g_frames_text + length, sizeof(g_frames_text) - length, "%d %s 0x%lx\n", i, image,
                         (unsigned long)frames[i]);
        }
        if (n < 0 || (size_t)n >= sizeof(g_frames_text) - length) { g_frames_text[length] = '\0'; break; }
        length += (size_t)n;
    }
}

#pragma mark - Hangs

/// Rewrites `hangs.txt`: the finished records, then the current one (`hang <ms>[ ongoing]` and its frames, dropping
/// frames that don't fit). `finished` makes the current record permanent.
static void write_hang(uint64_t ms, int ongoing, int finished) {
    size_t length = g_hangs_finished_length;
    int n = snprintf(g_hangs + length, sizeof(g_hangs) - length, "hang %llu%s\n", (unsigned long long)ms, ongoing ? " ongoing" : "");
    if (n < 0 || (size_t)n >= sizeof(g_hangs) - length) return;   // full: the record is dropped
    length += (size_t)n;
    size_t frames_length = strlen(g_frames_text);
    while (frames_length > 0 && length + frames_length > sizeof(g_hangs)) {
        // Keep whole lines: cut back to the end of the previous one.
        frames_length--;
        while (frames_length > 0 && g_frames_text[frames_length - 1] != '\n') frames_length--;
    }
    memcpy(g_hangs + length, g_frames_text, frames_length);
    length += frames_length;
    write_atomically(g_hangs_path, g_hangs, length);
    if (finished) { g_hangs_finished_length = length; g_hang_count++; }
}

static void pong(void *context) {
    uint64_t id = (uint64_t)(uintptr_t)context;
    uint64_t seen = atomic_load(&g_pong_id);
    while (id > seen && !atomic_compare_exchange_weak(&g_pong_id, &seen, id)) {}
    atomic_store(&g_pong_at_ns, now_ns());
}

static void *watch_main(void *unused) {
    (void)unused;
    uint64_t sent_id = atomic_load(&g_pong_id), sent_at = now_ns(), last_hang_write = 0;
    int capturing = 0;   // a hang was captured and hasn't ended
    while (atomic_load(&g_running)) {
        struct timespec tick = {0, OSW_WATCH_TICK_MS * (long)NS_PER_MS};
        nanosleep(&tick, NULL);
        if (!atomic_load(&g_running)) break;
        uint64_t now = now_ns();
        if (atomic_load(&g_pong_id) >= sent_id) {
            if (capturing) {
                uint64_t answered_at = atomic_load(&g_pong_at_ns);
                write_hang((answered_at > sent_at ? answered_at - sent_at : 0) / NS_PER_MS, 0, 1);
                capturing = 0;
            }
            sent_id = atomic_fetch_add(&g_last_ping_id, 1) + 1;
            sent_at = now;
            dispatch_async_f(dispatch_get_main_queue(), (void *)(uintptr_t)sent_id, pong);
        } else if (!capturing && now - sent_at >= OSW_WATCH_HANG_MS * NS_PER_MS && g_hang_count < OSW_WATCH_MAX_HANGS) {
            uintptr_t frames[OSW_WATCH_MAX_FRAMES];
            int count = copy_main_frames(frames, OSW_WATCH_MAX_FRAMES);
            symbolicate(frames, count);
            capturing = 1;
            write_hang((now - sent_at) / NS_PER_MS, 1, 0);
            last_hang_write = now;
        } else if (capturing && now - last_hang_write >= REWRITE_INTERVAL_NS) {
            write_hang((now - sent_at) / NS_PER_MS, 1, 0);
            last_hang_write = now;
        }
        sample_memory(now);
    }
    return NULL;
}

#pragma mark - Start and stop

int osw_watch_start(const char *dir) {
    if (!pthread_main_np() || dir == NULL || dir[0] == '\0') return -1;
    osw_watch_stop();
    if (snprintf(g_hangs_path, sizeof(g_hangs_path), "%s/hangs.txt", dir) >= (int)sizeof(g_hangs_path)) return -1;
    if (snprintf(g_memory_path, sizeof(g_memory_path), "%s/memory.txt", dir) >= (int)sizeof(g_memory_path)) return -1;
    g_main_thread = mach_thread_self();
    g_hangs_finished_length = 0;
    g_hang_count = 0;
    g_frames_text[0] = '\0';
    g_baseline_bytes = g_peak_bytes = footprint_bytes();
    g_written_peak_bytes = 0;
    g_last_memory_write_ns = 0;
    atomic_store(&g_pong_id, atomic_load(&g_last_ping_id));   // nothing outstanding
    write_memory();
    atomic_store(&g_running, 1);
    if (pthread_create(&g_thread, NULL, watch_main, NULL) != 0) {
        atomic_store(&g_running, 0);
        mach_port_deallocate(mach_task_self(), g_main_thread);
        g_main_thread = MACH_PORT_NULL;
        return -1;
    }
    g_started = 1;
    return 0;
}

void osw_watch_stop(void) {
    if (!g_started) return;
    atomic_store(&g_running, 0);
    pthread_join(g_thread, NULL);
    g_started = 0;
    sample_memory(now_ns());
    if (g_peak_bytes > g_written_peak_bytes) write_memory();
    mach_port_deallocate(mach_task_self(), g_main_thread);
    g_main_thread = MACH_PORT_NULL;
}
