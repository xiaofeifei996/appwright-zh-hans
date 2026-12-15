// Test probe for GuestCapture: installs capture into <dir>, then misbehaves on purpose.
// Usage: GuestCaptureProbe <dir> segv|leaf|exception-escapes|trap|abort|exception|flood|print-then-segv|hang|short-hang|memory
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include "GuestCapture.h"

static void crash_null(void) {
    volatile int *pointer = NULL;
    *pointer = 1;
}

// A frameless leaf that faults: the handler's own backtrace can't see it, only the saved pc can.
__attribute__((noinline, used)) void osw_probe_leaf_fault(volatile int *pointer) {
    *pointer = 1;
}

// Blocks the main queue for `ms` (passed as the context). Not a tail call, so it stays on the stack the watchdog walks.
__attribute__((noinline, used, disable_tail_calls)) void osw_probe_block_main(void *ms) {
    usleep((useconds_t)((uintptr_t)ms * 1000));
    __asm__ volatile("" ::: "memory");
}

static void stop_and_exit(void *unused) {
    (void)unused;
    osw_watch_stop();
    exit(0);
}

/// Watches the probe's own main thread: blocks it for `block_ms` after a short idle, then stops the watch and exits.
static void watch_then_block(const char *dir, unsigned block_ms) {
    if (osw_watch_start(dir) != 0) exit(67);
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                     (void *)(uintptr_t)block_ms, osw_probe_block_main);
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (300 + block_ms + 700) * NSEC_PER_MSEC), dispatch_get_main_queue(),
                     NULL, stop_and_exit);
    CFRunLoopRun();   // not dispatch_main(): that exits the main thread, which the watchdog must be able to walk
    exit(69);
}

static void watch_memory(const char *dir) {
    if (osw_watch_start(dir) != 0) exit(67);
    size_t size = 64 * 1024 * 1024;
    volatile char *block = malloc(size);
    if (!block) exit(68);
    for (size_t i = 0; i < size; i += 4096) block[i] = (char)i;   // touch every page so it counts
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), NULL, stop_and_exit);
    CFRunLoopRun();   // not dispatch_main(): that exits the main thread, which the watchdog must be able to walk
    exit(69);
}

int main(int argc, char **argv) {
    if (argc < 3) return 64;
    if (osw_capture_install(argv[1]) != 0) return 65;
    const char *mode = argv[2];
    // Past the watchdog's worst case (the threshold plus a tick before the ping goes out and a tick before it's
    // noticed), with room for tick drift; exactly the worst case missed the hang whenever the ticks ran late.
    if (strcmp(mode, "hang") == 0) watch_then_block(argv[1], OSW_WATCH_HANG_MS + 2 * OSW_WATCH_TICK_MS + 700);
    if (strcmp(mode, "short-hang") == 0) watch_then_block(argv[1], 200);
    if (strcmp(mode, "memory") == 0) watch_memory(argv[1]);
    if (strcmp(mode, "segv") == 0) crash_null();
    if (strcmp(mode, "leaf") == 0) osw_probe_leaf_fault(NULL);
    if (strcmp(mode, "trap") == 0) raise(SIGTRAP);
    if (strcmp(mode, "abort") == 0) abort();
    if (strcmp(mode, "exception") == 0) {
        const char *frames[] = {"0 probe 0x1 main + 4", "1 probe 0x2 start + 1"};
        osw_capture_record_exception("NSInvalidArgumentException", "-[Foo bar]: unrecognized selector\nsent to instance", frames, 2);
        abort();
    }
    if (strcmp(mode, "exception-escapes") == 0) {
        const char *frames[] = {"0 probe 0x1 main + 4"};
        osw_capture_record_exception("My\\nError\nName", "C:\\new\\folder\nsecond", frames, 1);
        abort();
    }
    if (strcmp(mode, "flood") == 0) {
        char line[1024];
        memset(line, 'x', sizeof(line) - 1);
        line[sizeof(line) - 1] = '\n';
        for (int i = 0; i < 2048; i++) fwrite(line, 1, sizeof(line), stderr);
        usleep(200000);
        crash_null();
    }
    if (strcmp(mode, "print-then-segv") == 0) {
        printf("booting\n");
        fprintf(stderr, "Fatal error: Unexpectedly found nil\n");
        crash_null();
    }
    return 66;
}
