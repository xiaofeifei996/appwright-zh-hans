// ondeviceswift P-12: see osw_notify_reply.h.
#include "osw_notify_reply.h"
#include <ctype.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define PATH_CAPACITY 1024
#define UUID_LENGTH 36

int osw_notify_token_ok(const char *token) {
    if (!token || strlen(token) != UUID_LENGTH) return 0;
    for (int i = 0; i < UUID_LENGTH; i++) {
        int dash = (i == 8 || i == 13 || i == 18 || i == 23);
        if (dash ? token[i] != '-' : !isxdigit((unsigned char)token[i])) return 0;
    }
    return 1;
}

static uint64_t real_now_ms(void *context) {
    (void)context;
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ULL;
}

static void real_sleep_ms(void *context, uint32_t ms) {
    (void)context;
    usleep((useconds_t)ms * 1000);
}

static int path_for(char *out, size_t capacity, const char *dir, const char *prefix, const char *token, const char *suffix) {
    int length = snprintf(out, capacity, "%s/%s%s%s", dir, prefix, token, suffix);
    return length > 0 && (size_t)length < capacity;
}

/// 0: nothing there yet; > 0: the reply's length, copied into `out` and removed; OSW_NOTIFY_REFUSED otherwise.
static int read_reply(const char *path, char *out, size_t cap) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        struct stat info;
        // ENOENT is "not yet"; anything at the name we can't open as a plain file (a link, ELOOP) is refused.
        return lstat(path, &info) == 0 ? OSW_NOTIFY_REFUSED : 0;
    }
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0 || info.st_size > OSW_NOTIFY_REPLY_MAX
        || (size_t)info.st_size > cap) {
        close(fd);
        return OSW_NOTIFY_REFUSED;
    }
    size_t want = (size_t)info.st_size, got = 0;
    while (got < want) {
        ssize_t n = read(fd, out + got, want - got);
        if (n <= 0) break;
        got += (size_t)n;
    }
    close(fd);
    if (got != want) return OSW_NOTIFY_REFUSED;
    unlink(path);
    return (int)got;
}

int osw_notify_await_reply(const char *dir, const char *token, uint32_t timeout_ms, osw_notify_now_ms_fn now_ms,
                           osw_notify_sleep_ms_fn sleep_ms, void *context, char *out, size_t cap) {
    char path[PATH_CAPACITY];
    if (!dir || !out || cap == 0 || !osw_notify_token_ok(token)) return OSW_NOTIFY_REFUSED;
    if (!path_for(path, sizeof(path), dir, "notify-", token, ".reply")) return OSW_NOTIFY_REFUSED;
    if (!now_ms) now_ms = real_now_ms;
    if (!sleep_ms) sleep_ms = real_sleep_ms;
    uint64_t deadline = now_ms(context) + timeout_ms;
    for (;;) {
        int result = read_reply(path, out, cap);
        if (result != 0) return result;
        uint64_t now = now_ms(context);
        if (now >= deadline) return OSW_NOTIFY_TIMEOUT;
        uint64_t left = deadline - now;
        sleep_ms(context, left < OSW_NOTIFY_POLL_MS ? (uint32_t)left : OSW_NOTIFY_POLL_MS);
    }
}

int osw_notify_write_request(const char *dir, const char *token, const char *bytes, size_t length) {
    char path[PATH_CAPACITY], temp[PATH_CAPACITY];
    if (!dir || !bytes || length == 0 || length > OSW_NOTIFY_REQUEST_MAX || !osw_notify_token_ok(token)) return -1;
    if (!path_for(path, sizeof(path), dir, "notify-", token, ".json")
        || !path_for(temp, sizeof(temp), dir, ".notify-", token, ".json.tmp")) return -1;
    int fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    size_t written = 0;
    while (written < length) {
        ssize_t n = write(fd, bytes + written, length - written);
        if (n <= 0) break;
        written += (size_t)n;
    }
    close(fd);
    if (written != length || renamex_np(temp, path, RENAME_EXCL) != 0) {
        unlink(temp);
        return -1;
    }
    return 0;
}
