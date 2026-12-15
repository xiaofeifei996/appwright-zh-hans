// ondeviceswift P-12: see GuestNotify.h.
#import "GuestNotify.h"
#import "osw_notify_reply.h"
@import Foundation;
@import UserNotifications;
#include <notify.h>
#include <objc/runtime.h>
#include <stdatomic.h>

const char *const OSWNotifyErrorDomain = "Appwright.Notifications";

static NSString *sDir;
static NSString *sNotifyName;
/// Concurrent: the reply waits (and completions). Request files are written on the serial `sWriteQueue`.
static dispatch_queue_t sQueue;
static dispatch_queue_t sWriteQueue;
/// The last `seq` handed out: each forwarded call takes the next one on the caller's thread, so the host can serve
/// requests in the guest's call order whatever order their files land in.
static _Atomic uint64_t sSequence;
static IMP sOriginalSettings;
static IMP sOriginalCurrent;
static _Atomic uint32_t sTimeoutOverrideMs;
/// Set only if `+currentNotificationCenter` raised (see OSWCurrentCenter).
static id sStandInCenter;
/// How long the original settings call gets to answer before a stand-in settings object answers instead.
static const int64_t kOriginalSettingsWaitMs = 3000;

static id OSWStandIn(void);

#ifdef DEBUG
void osw_notify_set_reply_timeout_ms(uint32_t timeoutMs) { atomic_store(&sTimeoutOverrideMs, timeoutMs); }
void *osw_notify_debug_stand_in(void) { return (__bridge void *)OSWStandIn(); }
#endif

static uint32_t OSWTimeout(uint32_t standard) {
    uint32_t override = atomic_load(&sTimeoutOverrideMs);
    return override > 0 ? override : standard;
}

static NSError *OSWError(NSString *message) {
    return [NSError errorWithDomain:@(OSWNotifyErrorDomain) code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

#pragma mark - Channel

/// Writes one request and signals the host; NO if it couldn't be written. Runs on `sWriteQueue`.
static BOOL OSWWrite(NSDictionary *request, NSString *token) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (!json || json.length > OSW_NOTIFY_REQUEST_MAX) return NO;
    if (osw_notify_write_request(sDir.fileSystemRepresentation, token.UTF8String, json.bytes, json.length) != 0) return NO;
    notify_post(sNotifyName.UTF8String);
    return YES;
}

/// Waits for the host's reply to `token`: the parsed reply, or nil on timeout or a refused reply. Blocks, so it runs
/// on `sQueue`'s concurrent workers, never the caller's thread.
static NSDictionary *OSWAwait(NSString *token, uint32_t timeoutMs) {
    char reply[OSW_NOTIFY_REPLY_MAX];
    int length = osw_notify_await_reply(sDir.fileSystemRepresentation, token.UTF8String, OSWTimeout(timeoutMs),
                                        NULL, NULL, NULL, reply, sizeof(reply));
    if (length <= 0) {
        // Nobody answered: take the request back so a host that comes late doesn't act on it.
        unlink([sDir stringByAppendingPathComponent:[NSString stringWithFormat:@"notify-%@.json", token]].fileSystemRepresentation);
        return nil;
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:reply length:(NSUInteger)length] options:0 error:nil];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

/// Numbers the request on the caller's thread, writes it in that order, then waits for the reply off the write queue.
static void OSWSendAsync(NSDictionary *request, uint32_t timeoutMs, void (^done)(NSDictionary *reply)) {
    NSMutableDictionary *numbered = [request mutableCopy];
    numbered[@"seq"] = @(atomic_fetch_add(&sSequence, 1) + 1);
    NSString *token = NSUUID.UUID.UUIDString;
    dispatch_async(sWriteQueue, ^{
        if (!OSWWrite(numbered, token)) {
            dispatch_async(sQueue, ^{ if (done) done(nil); });
            return;
        }
        dispatch_async(sQueue, ^{
            NSDictionary *reply = OSWAwait(token, timeoutMs);
            if (done) done(reply);
        });
    });
}

static BOOL OSWReplyOK(NSDictionary *reply) {
    id ok = reply[@"ok"];
    return [ok isKindOfClass:NSNumber.class] && [ok boolValue];
}

static UNAuthorizationStatus OSWStatus(NSDictionary *reply) {
    if (!OSWReplyOK(reply)) return UNAuthorizationStatusDenied;
    NSString *status = reply[@"status"];
    if (![status isKindOfClass:NSString.class]) return UNAuthorizationStatusDenied;
    if ([status isEqualToString:@"authorized"]) return UNAuthorizationStatusAuthorized;
    if ([status isEqualToString:@"provisional"]) return UNAuthorizationStatusProvisional;
    if ([status isEqualToString:@"notDetermined"]) return UNAuthorizationStatusNotDetermined;
    return UNAuthorizationStatusDenied;
}

#pragma mark - Request contents

static const NSCalendarUnit kForwardedUnits[] = {NSCalendarUnitYear, NSCalendarUnitMonth, NSCalendarUnitDay,
    NSCalendarUnitWeekday, NSCalendarUnitHour, NSCalendarUnitMinute, NSCalendarUnitSecond};
static NSString *const kForwardedKeys[] = {@"year", @"month", @"day", @"weekday", @"hour", @"minute", @"second"};

/// The calendar fields Appwright forwards, or nil when a field it can't forward (week of year, nanosecond...) is set.
static NSDictionary *OSWCalendarFields(NSDateComponents *components) {
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < sizeof(kForwardedUnits) / sizeof(kForwardedUnits[0]); i++) {
        NSInteger value = [components valueForComponent:kForwardedUnits[i]];
        if (value != NSDateComponentUndefined) fields[kForwardedKeys[i]] = @(value);
    }
    const NSCalendarUnit others[] = {NSCalendarUnitEra, NSCalendarUnitWeekOfMonth, NSCalendarUnitWeekOfYear,
        NSCalendarUnitWeekdayOrdinal, NSCalendarUnitQuarter, NSCalendarUnitYearForWeekOfYear, NSCalendarUnitNanosecond};
    for (size_t i = 0; i < sizeof(others) / sizeof(others[0]); i++) {
        if ([components valueForComponent:others[i]] != NSDateComponentUndefined) return nil;
    }
    return fields;
}

/// The features of `request` Appwright can't forward, by the wire format's names (empty: forwardable).
static NSArray<NSString *> *OSWUnsupported(UNNotificationRequest *request) {
    NSMutableArray *found = [NSMutableArray array];
    UNNotificationContent *content = request.content;
    if (content.attachments.count > 0) [found addObject:@"attachments"];
    if (content.sound && ![content.sound isEqual:UNNotificationSound.defaultSound]) [found addObject:@"customSound"];
    if (content.categoryIdentifier.length > 0) [found addObject:@"category"];
    UNNotificationTrigger *trigger = request.trigger;
    Class location = NSClassFromString(@"UNLocationNotificationTrigger");
    if (location && [trigger isKindOfClass:location]) {
        [found addObject:@"location"];
    } else if ([trigger isKindOfClass:UNCalendarNotificationTrigger.class]) {
        if (!OSWCalendarFields(((UNCalendarNotificationTrigger *)trigger).dateComponents)) [found addObject:@"otherTrigger"];
    } else if (![trigger isKindOfClass:UNTimeIntervalNotificationTrigger.class]) {
        [found addObject:@"otherTrigger"];   // nil (deliver now), push, or anything newer
    }
    return found;
}

static NSDictionary *OSWAddRequest(UNNotificationRequest *request) {
    UNNotificationContent *content = request.content;
    NSMutableDictionary *body = [@{@"v": @1, @"op": @"add", @"id": request.identifier ?: @"",
                                   @"title": content.title ?: @"", @"subtitle": content.subtitle ?: @"",
                                   @"body": content.body ?: @"", @"unsupported": @[]} mutableCopy];
    if (content.sound) body[@"sound"] = @"default";
    if (content.badge) body[@"badge"] = @(content.badge.integerValue);
    UNNotificationTrigger *trigger = request.trigger;
    if ([trigger isKindOfClass:UNTimeIntervalNotificationTrigger.class]) {
        body[@"trigger"] = @{@"interval": @(((UNTimeIntervalNotificationTrigger *)trigger).timeInterval), @"repeats": @(trigger.repeats)};
    } else {
        NSDictionary *fields = OSWCalendarFields(((UNCalendarNotificationTrigger *)trigger).dateComponents) ?: @{};
        body[@"trigger"] = @{@"calendar": fields, @"repeats": @(trigger.repeats)};
    }
    return body;
}

#pragma mark - Hooks

static void OSWRequestAuthorization(id self, SEL _cmd, UNAuthorizationOptions options, void (^completion)(BOOL, NSError *)) {
    OSWSendAsync(@{@"v": @1, @"op": @"authorize"}, OSW_NOTIFY_AUTHORIZE_TIMEOUT_MS, ^(NSDictionary *reply) {
        UNAuthorizationStatus status = OSWStatus(reply);
        if (completion) completion(status == UNAuthorizationStatusAuthorized || status == UNAuthorizationStatusProvisional, nil);
    });
}

/// Rewrites the settings' status (and the per-feature settings) to the host's; the ivars are readonly properties,
/// so KVC writes them directly. A device OS that refuses keeps the original values.
static void OSWApplyStatus(UNNotificationSettings *settings, UNAuthorizationStatus status) {
    BOOL on = status == UNAuthorizationStatusAuthorized || status == UNAuthorizationStatusProvisional;
    NSNumber *setting = @(on ? UNNotificationSettingEnabled : UNNotificationSettingDisabled);
    @try {
        [settings setValue:@(status) forKey:@"authorizationStatus"];
        for (NSString *key in @[@"alertSetting", @"soundSetting", @"badgeSetting", @"notificationCenterSetting", @"lockScreenSetting"]) {
            [settings setValue:setting forKey:key];
        }
    } @catch (NSException *exception) {
        NSLog(@"[GuestNotify] settings rewrite refused: %@", exception.name);
    }
}

/// The original's settings object, rewritten to the host's status. If the extension's center never answers (or is the
/// stand-in), an empty settings object answers instead, so the guest's completion always runs once.
static void OSWGetSettings(id self, SEL _cmd, void (^completion)(UNNotificationSettings *)) {
    OSWSendAsync(@{@"v": @1, @"op": @"settings"}, OSW_NOTIFY_DEFAULT_TIMEOUT_MS, ^(NSDictionary *reply) {
        UNAuthorizationStatus status = OSWStatus(reply);
        __block atomic_bool answered = false;
        void (^answer)(UNNotificationSettings *) = ^(UNNotificationSettings *settings) {
            if (atomic_exchange(&answered, true)) return;
            if (!settings) settings = class_createInstance(UNNotificationSettings.class, 0);
            OSWApplyStatus(settings, status);
            if (completion) completion(settings);
        };
        if (sOriginalSettings && self != sStandInCenter) {
            ((void (*)(id, SEL, void (^)(UNNotificationSettings *)))sOriginalSettings)(self, _cmd, answer);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kOriginalSettingsWaitMs * NSEC_PER_MSEC), sQueue, ^{ answer(nil); });
        } else {
            answer(nil);
        }
    });
}

static void OSWAdd(id self, SEL _cmd, UNNotificationRequest *request, void (^completion)(NSError *)) {
    NSArray *unsupported = OSWUnsupported(request);
    if (unsupported.count > 0) {
        // The host's wording for the first feature, without a round trip; nothing is written.
        NSDictionary *messages = @{@"attachments": @"Attachments aren't supported in Appwright.",
                                   @"customSound": @"Custom sounds aren't supported in Appwright; use the default sound.",
                                   @"category": @"Notification actions and categories aren't supported in Appwright.",
                                   @"location": @"Location triggers aren't supported in Appwright.",
                                   @"otherTrigger": @"Only time-interval and calendar triggers are supported in Appwright."};
        NSError *error = OSWError(messages[unsupported.firstObject]);
        dispatch_async(sQueue, ^{ if (completion) completion(error); });
        return;
    }
    OSWSendAsync(OSWAddRequest(request), OSW_NOTIFY_DEFAULT_TIMEOUT_MS, ^(NSDictionary *reply) {
        NSError *error = nil;
        if (!reply) {
            error = OSWError(@"Appwright didn't answer the notification request.");
        } else if (!OSWReplyOK(reply)) {
            id message = reply[@"error"];
            error = OSWError([message isKindOfClass:NSString.class] ? message : @"The notification couldn't be scheduled.");
        }
        if (completion) completion(error);
    });
}

static void OSWRemove(id self, SEL _cmd, NSArray<NSString *> *identifiers) {
    NSMutableArray *ids = [NSMutableArray array];
    for (id identifier in identifiers) if ([identifier isKindOfClass:NSString.class]) [ids addObject:identifier];
    OSWSendAsync(@{@"v": @1, @"op": @"remove", @"ids": ids}, OSW_NOTIFY_DEFAULT_TIMEOUT_MS, nil);
}

static void OSWRemoveAll(id self, SEL _cmd) {
    OSWSendAsync(@{@"v": @1, @"op": @"removeAll"}, OSW_NOTIFY_DEFAULT_TIMEOUT_MS, nil);
}

static id OSWStandIn(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sStandInCenter = class_createInstance(UNUserNotificationCenter.class, 0); });
    return sStandInCenter;
}

/// `+currentNotificationCenter`, kept from raising in an extension iOS doesn't know as an app: the original when it
/// works, else one stand-in center whose hooked calls still reach the host.
static id OSWCurrentCenter(id self, SEL _cmd) {
    @try {
        id center = ((id (*)(id, SEL))sOriginalCurrent)(self, _cmd);
        if (center) return center;
    } @catch (NSException *exception) {
        NSLog(@"[GuestNotify] currentNotificationCenter raised (%@): using a stand-in", exception.name);
    }
    return OSWStandIn();
}

static IMP OSWReplace(Class cls, SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(cls, selector);
    return method ? method_setImplementation(method, replacement) : NULL;
}

void osw_notify_install(const char *dir, const char *runId) {
    static atomic_bool installed;
    if (dir == NULL || dir[0] == '\0' || runId == NULL || runId[0] == '\0') return;
    if (!osw_notify_token_ok(runId) || atomic_exchange(&installed, true)) return;
    sDir = [NSString stringWithUTF8String:dir];
    sNotifyName = [NSString stringWithFormat:@"osw.notify.%s", runId];
    sQueue = dispatch_queue_create("osw.notify", DISPATCH_QUEUE_CONCURRENT);
    sWriteQueue = dispatch_queue_create("osw.notify.write", DISPATCH_QUEUE_SERIAL);
    Class center = UNUserNotificationCenter.class;
    OSWReplace(center, @selector(requestAuthorizationWithOptions:completionHandler:), (IMP)OSWRequestAuthorization);
    sOriginalSettings = OSWReplace(center, @selector(getNotificationSettingsWithCompletionHandler:), (IMP)OSWGetSettings);
    OSWReplace(center, @selector(addNotificationRequest:withCompletionHandler:), (IMP)OSWAdd);
    OSWReplace(center, @selector(removePendingNotificationRequestsWithIdentifiers:), (IMP)OSWRemove);
    OSWReplace(center, @selector(removeAllPendingNotificationRequests), (IMP)OSWRemoveAll);
    Method current = class_getClassMethod(center, @selector(currentNotificationCenter));
    if (current) sOriginalCurrent = method_setImplementation(current, (IMP)OSWCurrentCenter);
}
