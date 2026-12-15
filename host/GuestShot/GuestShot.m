// ondeviceswift P-10: see GuestShot.h.
#import "GuestShot.h"
#import "GuestTree.h"
#import "GuestAct.h"
@import UIKit;
#include <math.h>
#include <sys/stat.h>
#include <notify.h>
#include <dirent.h>
#include <fcntl.h>
#include <ctype.h>
#include <stdatomic.h>

static const double kMaxDelaySeconds = 30.0;   // P-11: run windows are up to 30 s

static void OSWCapture(NSString *dir) {
    NSData *png = OSWRenderPNG(OSWKeyWindow());
    if (!png) return;
    mkdir(dir.fileSystemRepresentation, 0755);

    // The tree first and the PNG last: the host treats shot.png as "both files are complete". Every scene window
    // is listed (alerts and sheets included); the PNG still draws the key window.
    NSData *tree = [OSWTreeWalk(OSWDefaultRoots()).text dataUsingEncoding:NSUTF8StringEncoding];
    OSWWriteAtomically(tree, [dir stringByAppendingPathComponent:@"tree.txt"]);
    OSWWriteAtomically(png, [dir stringByAppendingPathComponent:@"shot.png"]);
}

void osw_shot_schedule(const char *dir, double delaySeconds) {
    if (dir == NULL || dir[0] == '\0' || !(delaySeconds >= 0 && delaySeconds <= kMaxDelaySeconds)) return;   // NaN fails
    NSString *path = [NSString stringWithUTF8String:dir];
    if (path.length == 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try { OSWCapture(path); } @catch (NSException *exception) { NSLog(@"[GuestShot] capture failed: %@", exception.name); }
    });
}


#pragma mark - On demand

/// Request names are `req-<uuid>` (the host picks a fresh random token per tap), 40 characters in all.
static const size_t kTokenLength = 36;
/// The most directory entries one scan looks at. The folder holds a handful of files; a guest that floods it only
/// makes the scan stop early, never take longer.
static const NSUInteger kMaxScanEntries = 64;
/// The most captures answered in one guest's life (a button tap each), so planted request files can't keep it rendering.
static const NSUInteger kMaxAnswered = 200;

static NSString *sListenDir;
static NSMutableSet<NSString *> *sAnswered;   // claimed tokens; guarded by sLock
static NSLock *sLock;
static dispatch_queue_t sScanQueue;           // serial: folder scans never run on the main thread
static dispatch_source_t sDirWatch;
static int sNotifyToken = NOTIFY_TOKEN_INVALID;
static _Atomic bool sScanQueued;              // events that arrive while a scan is queued add nothing

/// A canonical UUID string (hex digits, dashes at 8, 13, 18, 23); nothing that could carry a path or a suffix.
static BOOL OSWIsToken(const char *text, size_t length) {
    if (length != kTokenLength) return NO;
    for (size_t i = 0; i < length; i++) {
        BOOL dash = (i == 8 || i == 13 || i == 18 || i == 23);
        if (dash ? text[i] != '-' : !isxdigit((unsigned char)text[i])) return NO;
    }
    return YES;
}

/// The token of a `req-<uuid>` entry (a screenshot) or, with `*isAct` set, of a `req-<uuid>.act` entry (P-11 steps);
/// nil for any other name, including the answers `req-<uuid>.png` and `req-<uuid>-<i>.json`.
static NSString *OSWRequestToken(const char *name, BOOL *isAct) {
    static const char kActSuffix[] = ".act";
    if (strncmp(name, "req-", 4) != 0) return nil;
    size_t length = strlen(name + 4);
    *isAct = length == kTokenLength + strlen(kActSuffix) && strcmp(name + 4 + kTokenLength, kActSuffix) == 0;
    if (!OSWIsToken(name + 4, *isAct ? kTokenLength : length)) return nil;
    return [[[NSString stringWithUTF8String:name + 4] substringToIndex:kTokenLength] uppercaseString];
}

/// True once per token: the first caller gets to answer it. Refuses everything past `kMaxAnswered`.
static BOOL OSWClaim(NSString *token) {
    [sLock lock];
    BOOL claimed = sAnswered.count < kMaxAnswered && ![sAnswered containsObject:token];
    if (claimed) [sAnswered addObject:token];   // before the capture: whatever it does, this token is answered at most once
    [sLock unlock];
    return claimed;
}

/// Renders the key window into `req-<token>.png`. Main thread only.
static void OSWAnswer(NSString *token) {
    @try {
        NSData *png = OSWRenderPNG(OSWKeyWindow());
        if (!png) return;
        OSWWriteAtomically(png, [sListenDir stringByAppendingFormat:@"/req-%@.png", token]);
    } @catch (NSException *exception) {
        NSLog(@"[GuestShot] on-demand capture failed: %@", exception.name);
    }
}

void osw_shot_now(const char *token) {
    if (!sListenDir || token == NULL || !OSWIsToken(token, strlen(token))) return;
    NSString *name = [[NSString stringWithUTF8String:token] uppercaseString];
    if (OSWClaim(name)) OSWAnswer(name);
}

static void OSWScheduleScan(void);

/// On the scan queue: looks at up to `kMaxScanEntries` entries for the first `req-<uuid>` not yet answered, claims it
/// and has the main queue answer it. At most one capture per scan: when that one is done the main queue asks for
/// another scan, so other main-thread work gets its turn between captures.
static void OSWScan(void) {
    atomic_store(&sScanQueued, false);
    DIR *directory = opendir(sListenDir.fileSystemRepresentation);
    if (!directory) return;
    NSString *found = nil, *foundName = nil;
    BOOL foundAct = NO;
    struct dirent *entry;
    for (NSUInteger seen = 0; seen < kMaxScanEntries && (entry = readdir(directory)) != NULL; seen++) {
        BOOL isAct = NO;
        NSString *token = OSWRequestToken(entry->d_name, &isAct);
        if (token && OSWClaim(token)) { found = token; foundAct = isAct; foundName = @(entry->d_name); break; }
    }
    closedir(directory);
    if (!found) return;
    if (foundAct) {
        // P-11: the steps run one at a time on the main queue; the next scan waits until the whole sequence is done.
        // The host names the file with an uppercase UUID; the token keeps the file's own spelling for the answers.
        NSString *token = [foundName substringWithRange:NSMakeRange(4, kTokenLength)];
        dispatch_async(dispatch_get_main_queue(), ^{
            osw_act_handle(sListenDir, token, nil, ^{ OSWScheduleScan(); });
        });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        OSWAnswer(found);
        OSWScheduleScan();   // yield, then look for the next request
    });
}

static void OSWScheduleScan(void) {
    if (!sListenDir || atomic_exchange(&sScanQueued, true)) return;
    dispatch_async(sScanQueue, ^{ OSWScan(); });
}

void osw_shot_listen(const char *dir, const char *runId) {
    if (dir == NULL || dir[0] == '\0' || runId == NULL || runId[0] == '\0' || sListenDir != nil) return;
    NSString *path = [NSString stringWithUTF8String:dir];
    NSString *name = [NSString stringWithFormat:@"osw.shot.%s", runId];
    if (path.length == 0) return;
    mkdir(dir, 0755);
    sAnswered = [NSMutableSet set];
    sLock = [NSLock new];
    sScanQueue = dispatch_queue_create("osw.shot.scan", DISPATCH_QUEUE_SERIAL);
    sListenDir = path;

    // Trigger 1: the host's Darwin notification. Whether it crosses the extension sandbox can only be seen on a device.
    // Both triggers only queue a scan on the background queue; neither touches the main thread.
    uint32_t status = notify_register_dispatch(name.UTF8String, &sNotifyToken, sScanQueue, ^(int token) { OSWScheduleScan(); });
    if (status != NOTIFY_STATUS_OK) sNotifyToken = NOTIFY_TOKEN_INVALID;

    // Trigger 2: a request file appearing in the folder. Plain kqueue on a directory, so it needs no IPC at all. The
    // guest's own log writes fire it too, which is why a scan is cheap and coalesced.
    int fd = open(dir, O_EVTONLY | O_DIRECTORY);
    if (fd >= 0) {
        sDirWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND, sScanQueue);
        dispatch_source_set_event_handler(sDirWatch, ^{ OSWScheduleScan(); });
        dispatch_source_set_cancel_handler(sDirWatch, ^{ close(fd); });
        dispatch_resume(sDirWatch);
    }
    // A request that landed before either trigger was armed.
    OSWScheduleScan();
}
