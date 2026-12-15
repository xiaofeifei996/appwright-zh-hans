// ondeviceswift P-11: see GuestAct.h.
#import "GuestAct.h"
#import "GuestTree.h"
#include "osw_resolve.h"
#include <dlfcn.h>
#include <sys/stat.h>

const NSUInteger OSWActMaxSteps = 9;
static const off_t kMaxRequestBytes = 16 * 1024;
// The host's caps (AgentRunSteps), checked again: the guest trusts no file.
static const NSInteger kMaxWaitMs = 2000;
static const NSUInteger kMaxLabelChars = 80;
static const NSUInteger kMaxTextChars = 500;
static const int64_t kSettlePollMs = 50;
static const int64_t kSettleMaxMs = 500;
static const CGFloat kScrollFraction = 0.8;
/// Views a search for a scroll view or text input may visit.
static const NSUInteger kMaxViewSearch = 2000;
static const NSUInteger kMaxControllerDepth = 32;

static NSString *const kStatusOK = @"ok";

void osw_act_enable_accessibility(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY | RTLD_LOCAL);
        void (*setEnabled)(Boolean) = library ? (void (*)(Boolean))dlsym(library, "_AXSApplicationAccessibilitySetEnabled") : NULL;
        if (setEnabled) setEnabled(true);
    });
}
static NSString *const kStatusStale = @"stale";
static NSString *const kStatusNotFound = @"notFound";
static NSString *const kStatusNoEffect = @"noEffect";

#pragma mark - Context

@implementation OSWActContext
+ (instancetype)defaultContext {
    OSWActContext *context = [OSWActContext new];
    context.roots = ^{ return OSWDefaultRoots(); };
    context.topController = ^UIViewController *{ return OSWKeyWindow().rootViewController; };
    context.shotView = ^UIView *{ return OSWKeyWindow(); };
    return context;
}
@end

#pragma mark - Request

/// The steps in `data`, each a dictionary with a known op and only its keys, within the host's caps; nil otherwise.
static NSArray<NSDictionary *> *OSWParseSteps(NSData *data) {
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSArray.class] || [root count] == 0 || [root count] > OSWActMaxSteps) return nil;
    NSDictionary<NSString *, NSSet *> *keys = @{
        @"tap": [NSSet setWithArray:@[@"op", @"id", @"label"]],
        @"scroll": [NSSet setWithArray:@[@"op", @"id", @"label", @"dir"]],
        @"type": [NSSet setWithArray:@[@"op", @"id", @"label", @"text", @"clear"]],
        @"back": [NSSet setWithObject:@"op"], @"wait": [NSSet setWithArray:@[@"op", @"ms"]], @"shot": [NSSet setWithObject:@"op"],
    };
    for (id step in root) {
        if (![step isKindOfClass:NSDictionary.class]) return nil;
        NSString *op = step[@"op"];
        if (![op isKindOfClass:NSString.class] || !keys[op] || ![[NSSet setWithArray:[step allKeys]] isSubsetOfSet:keys[op]]) return nil;
        id ident = step[@"id"], label = step[@"label"], text = step[@"text"], ms = step[@"ms"], dir = step[@"dir"];
        if (ident && (![ident isKindOfClass:NSNumber.class] || [ident integerValue] < 0 || [ident unsignedIntegerValue] >= OSWTreeMaxNodes)) return nil;
        if (label && (![label isKindOfClass:NSString.class] || [label length] == 0 || [label length] > kMaxLabelChars * 2)) return nil;
        if ([op isEqualToString:@"tap"] && (!ident || !label)) return nil;
        if ([op isEqualToString:@"type"] && (!ident || ![text isKindOfClass:NSString.class] || [text length] > kMaxTextChars * 2)) return nil;
        if ([op isEqualToString:@"scroll"] && !([dir isEqual:@"up"] || [dir isEqual:@"down"])) return nil;
        if ([op isEqualToString:@"wait"] && (![ms isKindOfClass:NSNumber.class] || [ms integerValue] < 1 || [ms integerValue] > kMaxWaitMs)) return nil;
    }
    return root;
}

/// The request file, when it is a regular file within the size cap.
static NSData *OSWReadRequest(NSString *path) {
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0 || info.st_size > kMaxRequestBytes) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingUncached error:nil];
    return data.length <= (NSUInteger)kMaxRequestBytes ? data : nil;
}

#pragma mark - Views and controllers

static BOOL OSWIsInside(UIView *view, NSArray<UIView *> *roots) {
    for (UIView *root in roots) if ([view isDescendantOfView:root]) return YES;
    return NO;
}

/// The frontmost view in `roots` under the element's centre: where a finger on it would land.
static UIView *OSWViewUnder(NSObject *element, NSArray<UIView *> *roots) {
    if ([element isKindOfClass:UIView.class]) return (UIView *)element;
    CGRect frame = element.accessibilityFrame;   // screen points
    CGPoint centre = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    for (UIView *root in roots.reverseObjectEnumerator) {
        UIWindow *window = root.window ?: ([root isKindOfClass:UIWindow.class] ? (UIWindow *)root : nil);
        if (!window) continue;
        CGPoint inRoot = [root convertPoint:[window convertPoint:centre fromWindow:nil] fromView:window];
        UIView *hit = [root hitTest:inRoot withEvent:nil];
        if (hit) return hit;
    }
    return nil;
}

/// Breadth-first over `root`'s subviews (bounded), returning the first view `match` accepts.
static UIView *OSWFindView(UIView *root, BOOL (^match)(UIView *view)) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger visited = 0; queue.count > 0 && visited < kMaxViewSearch; visited++) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view.hidden || view.alpha < 0.01) continue;
        if (match(view)) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static BOOL OSWCanScroll(UIScrollView *scroll) {
    return scroll.scrollEnabled && scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom
        > scroll.bounds.size.height + 1;
}

/// The scroll view that holds `view`, or else the largest scrollable one in `roots`.
static UIScrollView *OSWScrollViewFor(UIView *view, NSArray<UIView *> *roots) {
    for (UIView *ancestor = view; ancestor && OSWIsInside(ancestor, roots); ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:UIScrollView.class] && OSWCanScroll((UIScrollView *)ancestor)) return (UIScrollView *)ancestor;
    }
    if (view) return nil;   // the agent named an element that isn't in a scroll view: don't scroll something else
    __block UIScrollView *largest = nil;
    for (UIView *root in roots) {
        OSWFindView(root, ^BOOL(UIView *candidate) {
            if ([candidate isKindOfClass:UIScrollView.class] && OSWCanScroll((UIScrollView *)candidate)) {
                CGFloat area = candidate.bounds.size.width * candidate.bounds.size.height;
                if (!largest || area > largest.bounds.size.width * largest.bounds.size.height) largest = (UIScrollView *)candidate;
            }
            return NO;
        });
    }
    return largest;
}

static UIResponder<UIKeyInput> *OSWTextInputIn(UIView *view) {
    for (UIView *ancestor = view; ancestor; ancestor = ancestor.superview) {
        if ([ancestor conformsToProtocol:@protocol(UIKeyInput)]) return (UIResponder<UIKeyInput> *)ancestor;
    }
    return (UIResponder<UIKeyInput> *)OSWFindView(view, ^BOOL(UIView *candidate) {
        return [candidate conformsToProtocol:@protocol(UIKeyInput)];
    });
}

/// The controller on screen: down the presented, navigation, tab and visible-child chain from `top`.
static NSArray<UIViewController *> *OSWControllerChain(UIViewController *top) {
    NSMutableArray<UIViewController *> *chain = [NSMutableArray array];
    UIViewController *controller = top;
    for (NSUInteger depth = 0; controller && depth < kMaxControllerDepth; depth++) {
        [chain addObject:controller];
        UIViewController *next = nil;
        if (controller.presentedViewController && !controller.presentedViewController.isBeingDismissed) {
            next = controller.presentedViewController;
        } else if ([controller isKindOfClass:UINavigationController.class]) {
            next = ((UINavigationController *)controller).topViewController;
        } else if ([controller isKindOfClass:UITabBarController.class]) {
            next = ((UITabBarController *)controller).selectedViewController;
        } else {
            for (UIViewController *child in controller.childViewControllers.reverseObjectEnumerator) {
                if (child.isViewLoaded && child.view.window && !child.view.hidden) { next = child; break; }
            }
        }
        controller = next;
    }
    return chain;
}

#pragma mark - Actions

static BOOL OSWTap(NSObject *element, NSArray<UIView *> *roots) {
    if ([element accessibilityActivate]) return YES;
    UIView *view = OSWViewUnder(element, roots);
    for (UIView *ancestor = view; ancestor && OSWIsInside(ancestor, roots); ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:UISwitch.class]) {
            UISwitch *toggle = (UISwitch *)ancestor;
            if (!toggle.enabled) return NO;
            [toggle setOn:!toggle.isOn animated:YES];
            [toggle sendActionsForControlEvents:UIControlEventValueChanged];
            return YES;
        }
        if ([ancestor isKindOfClass:UIControl.class]) {
            UIControl *control = (UIControl *)ancestor;
            if (!control.enabled) return NO;
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
    }
    return NO;
}

static BOOL OSWScroll(NSObject *element, BOOL down, NSArray<UIView *> *roots) {
    UIView *view = element ? OSWViewUnder(element, roots) : nil;
    UIScrollView *scroll = OSWScrollViewFor(view, roots);
    if (scroll) {
        UIEdgeInsets inset = scroll.adjustedContentInset;
        CGFloat minimum = -inset.top;
        CGFloat maximum = MAX(minimum, scroll.contentSize.height + inset.bottom - scroll.bounds.size.height);
        CGFloat target = scroll.contentOffset.y + (down ? 1 : -1) * kScrollFraction * scroll.bounds.size.height;
        target = MIN(MAX(target, minimum), maximum);
        if (fabs(target - scroll.contentOffset.y) < 0.5) return NO;   // already at that end
        [scroll setContentOffset:CGPointMake(scroll.contentOffset.x, target) animated:NO];
        return YES;
    }
    NSObject *target = element ?: roots.lastObject;
    return [target accessibilityScroll:down ? UIAccessibilityScrollDirectionDown : UIAccessibilityScrollDirectionUp];
}

static BOOL OSWType(NSObject *element, NSString *text, BOOL clear, NSArray<UIView *> *roots) {
    UIView *view = OSWViewUnder(element, roots);
    UIResponder<UIKeyInput> *input = view ? OSWTextInputIn(view) : nil;
    if (!input || ([input isKindOfClass:UIView.class] && !OSWIsInside((UIView *)input, roots))) return NO;
    if (!input.isFirstResponder && ![input becomeFirstResponder]) return NO;
    if (clear && input.hasText) {
        if ([input respondsToSelector:@selector(selectAll:)]) [(id)input selectAll:nil];
        [input deleteBackward];
    }
    if (text.length > 0) [input insertText:text];
    return YES;
}

/// VoiceOver's escape from the screen's controller up, then popping the topmost navigation stack, then dismissing the
/// topmost presented controller; all within the context.
static BOOL OSWBack(OSWActContext *context, NSArray<UIView *> *roots) {
    NSArray<UIViewController *> *chain = OSWControllerChain(context.topController ? context.topController() : nil);
    UIViewController *screen = chain.lastObject;
    if (screen.isViewLoaded) {
        for (UIView *view = screen.view; view && OSWIsInside(view, roots); view = view.superview) {
            if ([view accessibilityPerformEscape]) return YES;
        }
    }
    for (UIViewController *controller in chain.reverseObjectEnumerator) {
        if ([controller isKindOfClass:UINavigationController.class] && ((UINavigationController *)controller).viewControllers.count > 1) {
            [(UINavigationController *)controller popViewControllerAnimated:YES];
            return YES;
        }
    }
    // Only a controller presented by one earlier in the chain: a child's `presentingViewController` can be whatever
    // presented the context's own top controller, which is outside the context.
    for (NSUInteger i = chain.count; i > 1; i--) {
        UIViewController *presenter = chain[i - 2];
        if (presenter.presentedViewController == chain[i - 1]) {
            [presenter dismissViewControllerAnimated:YES completion:nil];
            return YES;
        }
    }
    return NO;
}

#pragma mark - Sequence

@interface OSWActRun : NSObject
@property (nonatomic) NSString *dir;
@property (nonatomic) NSString *token;
@property (nonatomic) NSArray<NSDictionary *> *steps;
@property (nonatomic) OSWActContext *context;
@property (nonatomic, copy) void (^done)(void);
@end

@implementation OSWActRun
@end

static void OSWRunStep(OSWActRun *run, NSUInteger index);

static void OSWAnswer(OSWActRun *run, NSUInteger index, NSString *status, NSString *tree, BOOL shot) {
    NSString *base = [run.dir stringByAppendingFormat:@"/req-%@-%lu", run.token, (unsigned long)index];
    // Drawn first, so a render that fails can say so (`noShot`) and the host doesn't wait for a PNG that won't come.
    NSData *png = shot ? OSWRenderPNG(run.context.shotView ? run.context.shotView() : nil) : nil;
    NSMutableDictionary *answer = [@{@"status": status, @"tree": tree ?: @""} mutableCopy];
    if (shot && !png) answer[@"noShot"] = @YES;
    NSData *json = [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
    if (json) OSWWriteAtomically(json, [base stringByAppendingString:@".json"]);
    if (png) OSWWriteAtomically(png, [base stringByAppendingString:@".png"]);   // last: its presence means the step is done
    dispatch_async(dispatch_get_main_queue(), ^{ OSWRunStep(run, index + 1); });
}

static NSString *OSWWalkText(OSWActRun *run) {
    return OSWTreeWalk(run.context.roots ? run.context.roots() : @[]).text;
}

/// Walks every 50 ms until two walks match or 500 ms have passed, then answers with the last walk.
static void OSWSettle(OSWActRun *run, NSUInteger index, NSString *before, NSString *previous, int64_t waitedMs) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kSettlePollMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSString *now = OSWWalkText(run);
        int64_t waited = waitedMs + kSettlePollMs;
        if (![now isEqualToString:previous] && waited < kSettleMaxMs) { OSWSettle(run, index, before, now, waited); return; }
        OSWAnswer(run, index, [now isEqualToString:before] ? kStatusNoEffect : kStatusOK, now, NO);
    });
}

/// The element a step names in this walk, or the status that says why there is none.
static NSObject *OSWResolve(NSDictionary *step, OSWTreeSnapshot *snapshot, NSString **status) {
    NSArray<NSString *> *labels = snapshot.labels;
    NSUInteger count = MIN(labels.count, OSWTreeMaxNodes);
    const char *cLabels[OSWTreeMaxNodes];
    for (NSUInteger i = 0; i < count; i++) cLabels[i] = labels[i].UTF8String;
    NSString *label = step[@"label"] ? OSWClean(step[@"label"]) : nil;
    int found = osw_resolve(cLabels, count, [step[@"id"] intValue], label.UTF8String);
    if (found >= 0) return snapshot.elements[(NSUInteger)found];
    *status = found == OSW_RESOLVE_STALE ? kStatusStale : kStatusNotFound;
    return nil;
}

static void OSWRunStep(OSWActRun *run, NSUInteger index) {
    if (index >= run.steps.count) { if (run.done) run.done(); return; }
    @autoreleasepool {
        NSDictionary *step = run.steps[index];
        NSString *op = step[@"op"];
        NSArray<UIView *> *roots = run.context.roots ? run.context.roots() : @[];
        OSWTreeSnapshot *before = OSWTreeWalk(roots);
        @try {
            if ([op isEqualToString:@"shot"]) { OSWAnswer(run, index, kStatusOK, before.text, YES); return; }
            if ([op isEqualToString:@"wait"]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, [step[@"ms"] longLongValue] * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    OSWAnswer(run, index, kStatusOK, OSWWalkText(run), NO);
                });
                return;
            }
            NSString *status = nil;
            NSObject *element = nil;
            if (step[@"id"]) {
                element = OSWResolve(step, before, &status);
                if (!element) { OSWAnswer(run, index, status, before.text, NO); return; }
            }
            BOOL acted = NO;
            if ([op isEqualToString:@"tap"]) acted = OSWTap(element, roots);
            else if ([op isEqualToString:@"scroll"]) acted = OSWScroll(element, [step[@"dir"] isEqual:@"down"], roots);
            else if ([op isEqualToString:@"type"]) acted = OSWType(element, step[@"text"], [step[@"clear"] boolValue], roots);
            else if ([op isEqualToString:@"back"]) acted = OSWBack(run.context, roots);
            if (!acted) { OSWAnswer(run, index, kStatusNoEffect, before.text, NO); return; }
            OSWSettle(run, index, before.text, before.text, 0);
        } @catch (NSException *exception) {
            NSLog(@"[GuestAct] step %lu failed: %@", (unsigned long)index, exception.name);
            OSWAnswer(run, index, kStatusNoEffect, before.text, NO);
        }
    }
}

void osw_act_handle(NSString *dir, NSString *token, OSWActContext *context, void (^done)(void)) {
    NSData *data = OSWReadRequest([dir stringByAppendingFormat:@"/req-%@.act", token]);
    NSArray<NSDictionary *> *steps = data ? OSWParseSteps(data) : nil;
    if (!steps) { if (done) done(); return; }
    OSWActRun *run = [OSWActRun new];
    run.dir = dir;
    run.token = token;
    run.steps = steps;
    run.context = context ?: [OSWActContext defaultContext];
    run.done = done;
    OSWRunStep(run, 0);
}
