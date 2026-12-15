// ondeviceswift P-11: see GuestDiag.h.
#import "GuestDiag.h"
#import <Foundation/Foundation.h>
#import <OSLog/OSLog.h>
#include "osw_logfilter.h"
#include "osw_watch.h"
#include <fcntl.h>
#include <unistd.h>

static const uint64_t kPollIntervalMs = 500;
static const off_t kMaxLogBytes = 64 * 1024;
static NSString *const kTruncationMarker = @"[oslog truncated at 64 KB]\n";
static NSString *const kUnavailablePrefix = @"oslog unavailable: ";
/// The most new entries one poll copies, so a flood can't keep the utility queue busy.
static const NSUInteger kMaxEntriesPerPoll = 2000;

static dispatch_queue_t sQueue;          // serial: every poll and file write happens here
static dispatch_source_t sTimer;
static OSLogStore *sStore;
static NSDate *sLastDate;
static int sLogFD = -1;
static off_t sLogBytes;
static BOOL sTruncated;
static NSDateFormatter *sFormatter;

static void OSWAppend(NSString *text) {
    if (sLogFD < 0 || sTruncated) return;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (sLogBytes + (off_t)data.length > kMaxLogBytes) {
        NSData *marker = [kTruncationMarker dataUsingEncoding:NSUTF8StringEncoding];
        write(sLogFD, marker.bytes, marker.length);
        sTruncated = YES;
        return;
    }
    if (write(sLogFD, data.bytes, data.length) == (ssize_t)data.length) sLogBytes += (off_t)data.length;
}

static NSString *OSWLevel(OSLogEntryLogLevel level) {
    switch (level) {
        case OSLogEntryLogLevelDebug: return @"debug";
        case OSLogEntryLogLevelInfo: return @"info";
        case OSLogEntryLogLevelNotice: return @"notice";
        case OSLogEntryLogLevelError: return @"error";
        case OSLogEntryLogLevelFault: return @"fault";
        default: return @"log";
    }
}

/// On `sQueue`: appends the entries newer than the last one copied.
static void OSWPoll(void) {
    if (!sStore || sTruncated) return;
    @autoreleasepool {
        NSError *error = nil;
        OSLogPosition *position = sLastDate ? [sStore positionWithDate:sLastDate] : nil;
        OSLogEnumerator *entries = [sStore entriesEnumeratorWithOptions:0 position:position predicate:nil error:&error];
        if (!entries) return;
        NSUInteger taken = 0;
        for (OSLogEntry *entry in entries) {
            // The position is inclusive and coarse: older entries come first and don't count toward the cap, or a
            // process with a long log history would spend every poll on them and never reach this launch's entries.
            if (sLastDate && [entry.date compare:sLastDate] != NSOrderedDescending) continue;
            if (++taken > kMaxEntriesPerPoll) break;
            sLastDate = entry.date;
            if (![entry isKindOfClass:OSLogEntryLog.class]) continue;
            OSLogEntryLog *log = (OSLogEntryLog *)entry;
            if (!osw_log_entry_kept(log.subsystem.UTF8String, log.sender.UTF8String)) continue;
            NSString *message = [[log.composedMessage stringByReplacingOccurrencesOfString:@"\r" withString:@" "]
                                 stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            NSString *source = log.subsystem.length > 0 ? [NSString stringWithFormat:@"%@/%@", log.subsystem, log.category ?: @""] : log.sender ?: @"";
            OSWAppend([NSString stringWithFormat:@"%@ %@ [%@] %@\n", [sFormatter stringFromDate:log.date], OSWLevel(log.level), source, message]);
        }
    }
}

static void OSWStopPolling(void) {
    if (sTimer) { dispatch_source_cancel(sTimer); sTimer = nil; }
    if (sQueue) {
        dispatch_sync(sQueue, ^{
            if (sLogFD >= 0) { close(sLogFD); sLogFD = -1; }
            sStore = nil;
        });
    }
}

void osw_diag_start(const char *dir) {
    if (dir == NULL || dir[0] == '\0') return;
    osw_diag_stop();
    NSString *folder = [NSString stringWithUTF8String:dir];
    if (folder.length == 0) return;
    if (!sQueue) {
        sQueue = dispatch_queue_create("osw.diag.oslog", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        sFormatter = [NSDateFormatter new];
        sFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        sFormatter.dateFormat = @"HH:mm:ss.SSS";
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    osw_watch_start(dir);   // from the main thread, as it requires

    NSString *path = [folder stringByAppendingPathComponent:@"oslog.txt"];
    NSDate *launch = [NSDate date];
    dispatch_sync(sQueue, ^{
        sLogFD = -1; sLogBytes = 0; sTruncated = NO;
        sLastDate = launch;   // this launch's entries only, never what the process logged before
        NSError *error = nil;
        sStore = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&error];
        if (!sStore) {
            // Tell the host the store refused, so the run result can say Logger output is unavailable.
            NSString *reason = [(error.localizedDescription ?: @"unknown") stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            NSData *line = [[NSString stringWithFormat:@"%@%@\n", kUnavailablePrefix, reason] dataUsingEncoding:NSUTF8StringEncoding];
            [line writeToFile:path atomically:YES];
            return;
        }
        sLogFD = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0644);
    });
    if (!sStore) return;
    sTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sQueue);
    dispatch_source_set_timer(sTimer, dispatch_time(DISPATCH_TIME_NOW, kPollIntervalMs * NSEC_PER_MSEC), kPollIntervalMs * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(sTimer, ^{ OSWPoll(); });
    dispatch_resume(sTimer);
}

void osw_diag_stop(void) {
    OSWStopPolling();
    osw_watch_stop();
}
