// ondeviceswift P-10/P-11: see GuestTree.h.
#import "GuestTree.h"
#include <math.h>

const NSUInteger OSWTreeMaxNodes = 400;
static const NSUInteger kTreeCapBytes = 4096;   // UTF-8 bytes; the host caps again; keep in step with ScreenTree.defaultCap
static const NSUInteger kMaxDepth = 24;
static const NSUInteger kMaxLabelChars = 80;
/// Views the modal search may visit: it looks at plain views only, so it can afford more than the walk.
static const NSUInteger kMaxModalSearch = 4000;
static const CGFloat kMaxScale = 2.0;
/// The most pixels the capture renders (width * height * scale^2): about 12 MP, a few tens of MB of bitmap.
static const double kMaxPixels = 12.0 * 1000 * 1000;

@interface OSWTreeSnapshot ()
@property (nonatomic, readwrite) NSString *text;
@property (nonatomic, readwrite) NSArray<NSObject *> *elements;
@property (nonatomic, readwrite) NSArray<NSString *> *labels;
@end

@implementation OSWTreeSnapshot
@end

#pragma mark - Windows

/// UIApplication is reached by name: this file is built extension-safe, where `sharedApplication` is unavailable.
static NSSet *OSWConnectedScenes(void) {
    id app = [NSClassFromString(@"UIApplication") valueForKey:@"sharedApplication"];
    return [app valueForKey:@"connectedScenes"];
}

UIWindow *OSWKeyWindow(void) {
    UIWindow *fallback = nil;
    for (id scene in OSWConnectedScenes()) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = scene;
        if (windowScene.keyWindow) return windowScene.keyWindow;
        if (!fallback) fallback = windowScene.windows.firstObject;
    }
    return fallback;
}

/// The keyboard's windows list every key: noise that would fill the 4 KB.
static BOOL OSWIsKeyboardWindow(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return [name containsString:@"Keyboard"] || [name containsString:@"TextEffects"];
}

NSArray<UIView *> *OSWDefaultRoots(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (id scene in OSWConnectedScenes()) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01 || OSWIsKeyboardWindow(window)) continue;
            [windows addObject:window];
        }
    }
    // Stable: windows on one level keep their scene order.
    return [windows sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : a.windowLevel > b.windowLevel ? NSOrderedDescending : NSOrderedSame;
    }];
}

#pragma mark - Walk

NSString *OSWClean(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length == 0) return @"";
    NSString *flat = [[text stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                      stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    if (flat.length <= kMaxLabelChars) return flat;
    // Cut before the character that straddles the limit, never inside it.
    NSUInteger cut = [flat rangeOfComposedCharacterSequenceAtIndex:kMaxLabelChars].location;
    return [[flat substringToIndex:cut] stringByAppendingString:@"…"];
}

static NSString *OSWTypeFor(NSObject *element, UIAccessibilityTraits traits) {
    if ([element isKindOfClass:UISwitch.class]) return @"Toggle";
    if (@available(iOS 17.0, *)) { if (traits & UIAccessibilityTraitToggleButton) return @"Toggle"; }
    if ([element isKindOfClass:UITextField.class] || [element isKindOfClass:UITextView.class]) return @"TextField";
    if (traits & UIAccessibilityTraitSearchField) return @"TextField";
    if (traits & UIAccessibilityTraitButton) return @"Button";
    if (traits & UIAccessibilityTraitLink) return @"Link";
    if (traits & UIAccessibilityTraitHeader) return @"Header";
    if (traits & UIAccessibilityTraitImage) return @"Image";
    if (traits & UIAccessibilityTraitAdjustable) return @"Slider";
    return @"Text";
}

typedef struct {
    __unsafe_unretained NSMutableString *out;
    __unsafe_unretained NSMutableArray<NSObject *> *elements;
    __unsafe_unretained NSMutableArray<NSString *> *labels;
    __unsafe_unretained UIWindow *reference;   // frames are in this window's points
    NSUInteger nodes;
    NSUInteger bytes;   // UTF-8 length of `out`: labels may be CJK or emoji, so UTF-16 units undercount
    BOOL full;
} OSWTree;

static CGRect OSWFrame(NSObject *element, OSWTree *tree) {
    if ([element isKindOfClass:UIView.class]) {
        UIView *view = (UIView *)element;
        UIView *target = tree->reference && view.window == tree->reference ? tree->reference : nil;
        return [view convertRect:view.bounds toView:target];
    }
    CGRect screen = element.accessibilityFrame;   // other elements report screen points
    return tree->reference ? [tree->reference convertRect:screen fromWindow:nil] : screen;
}

/// Numbers the element and appends its line while the text has room.
static void OSWList(OSWTree *tree, NSUInteger depth, NSObject *element, NSString *type, NSString *label, NSString *value,
                    BOOL control) {
    NSUInteger number = tree->elements.count;
    [tree->elements addObject:element];
    [tree->labels addObject:label];
    if (tree->full) return;
    CGRect frame = OSWFrame(element, tree);
    NSString *shownValue = value.length > 0 && ![value isEqualToString:label] ? [NSString stringWithFormat:@" = \"%@\"", value] : @"";
    NSString *line = [NSString stringWithFormat:@"%*s[%lu] %@ \"%@\"%@ %d,%d,%d,%d%@\n", (int)(depth * 2), "",
                      (unsigned long)number, type, label, shownValue,
                      (int)lround(frame.origin.x), (int)lround(frame.origin.y), (int)lround(frame.size.width),
                      (int)lround(frame.size.height), control ? @" control" : @""];
    NSUInteger lineBytes = [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (tree->bytes + lineBytes > kTreeCapBytes) { tree->full = YES; return; }
    [tree->out appendString:line];
    tree->bytes += lineBytes;
}

static BOOL OSWIsHidden(id node) {
    return [node isKindOfClass:UIView.class] && (((UIView *)node).hidden || ((UIView *)node).alpha < 0.01);
}

/// Walks accessibility elements: a node that is itself an element is listed, otherwise its `accessibilityElements`
/// (SwiftUI's) or its subviews are searched. Returns how many elements it listed.
static NSUInteger OSWWalk(NSObject *node, NSUInteger depth, OSWTree *tree) {
    if (tree->nodes >= OSWTreeMaxNodes || depth > kMaxDepth) return 0;
    tree->nodes++;
    if (node.isAccessibilityElement) {
        UIAccessibilityTraits traits = node.accessibilityTraits;
        if (traits & UIAccessibilityTraitKeyboardKey) return 0;
        NSString *rawLabel = node.accessibilityLabel;
        NSString *label = OSWClean(rawLabel.length > 0 ? rawLabel : node.accessibilityValue);
        NSString *value = rawLabel.length > 0 ? OSWClean(node.accessibilityValue) : @"";
        BOOL control = (traits & (UIAccessibilityTraitButton | UIAccessibilityTraitLink | UIAccessibilityTraitAdjustable)) ||
                       [node isKindOfClass:UIControl.class];
        if (label.length == 0 && !control) return 0;
        OSWList(tree, depth, node, OSWTypeFor(node, traits), label, value, control);
        return 1;
    }
    NSArray *children = node.accessibilityElements;
    if (children.count == 0 && [node isKindOfClass:UIView.class]) children = ((UIView *)node).subviews;
    NSUInteger added = 0;
    for (id child in children) {
        if (OSWIsHidden(child) || ![child isKindOfClass:NSObject.class]) continue;
        added += OSWWalk(child, depth + 1, tree);
    }
    return added;
}

/// Fallback when accessibility yields nothing: list the plain UIKit views that show text or take input.
static void OSWWalkViews(UIView *view, NSUInteger depth, OSWTree *tree) {
    if (tree->nodes >= OSWTreeMaxNodes || depth > kMaxDepth || OSWIsHidden(view)) return;
    tree->nodes++;
    NSString *label = nil, *value = nil, *type = nil;
    if ([view isKindOfClass:UILabel.class]) { label = ((UILabel *)view).text; type = @"Text"; }
    else if ([view isKindOfClass:UIButton.class]) { label = [((UIButton *)view) titleForState:UIControlStateNormal]; type = @"Button"; }
    else if ([view isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)view;
        label = field.placeholder.length > 0 ? field.placeholder : field.text;
        value = field.placeholder.length > 0 ? field.text : nil;
        type = @"TextField";
    }
    else if ([view isKindOfClass:UISwitch.class]) { value = ((UISwitch *)view).isOn ? @"1" : @"0"; type = @"Toggle"; }
    if (type) OSWList(tree, depth, view, type, OSWClean(label), OSWClean(value), [view isKindOfClass:UIControl.class]);
    for (UIView *child in view.subviews) OSWWalkViews(child, depth + 1, tree);
}

static void OSWFindModal(UIView *view, NSUInteger depth, NSUInteger *budget, UIView *__strong *found) {
    if (*budget == 0 || depth > 64 || OSWIsHidden(view)) return;
    (*budget)--;
    if (view.accessibilityViewIsModal) *found = view;   // later in paint order is further in front
    for (UIView *child in view.subviews) OSWFindModal(child, depth + 1, budget, found);
}

/// The frontmost visible view with `accessibilityViewIsModal` in `roots`, or nil.
static UIView *OSWFrontmostModal(NSArray<UIView *> *roots) {
    UIView *found = nil;
    NSUInteger budget = kMaxModalSearch;
    for (UIView *root in roots) OSWFindModal(root, 0, &budget, &found);
    return found;
}

OSWTreeSnapshot *OSWTreeWalk(NSArray<UIView *> *roots) {
    UIView *first = roots.firstObject;
    UIWindow *reference = first.window ?: ([first isKindOfClass:UIWindow.class] ? (UIWindow *)first : nil);
    CGSize size = reference ? reference.bounds.size : first.bounds.size;
    NSMutableString *out = [NSMutableString stringWithFormat:@"screen %dx%d\n", (int)lround(size.width), (int)lround(size.height)];
    UIView *modal = OSWFrontmostModal(roots);
    NSArray<UIView *> *walked = modal ? @[modal] : roots;

    NSMutableArray *elements = [NSMutableArray array];
    NSMutableArray *labels = [NSMutableArray array];
    OSWTree tree = { out, elements, labels, reference, 0, [out lengthOfBytesUsingEncoding:NSUTF8StringEncoding], NO };
    NSUInteger listed = 0;
    for (UIView *root in walked) listed += OSWWalk(root, 0, &tree);
    if (listed == 0) {
        [out setString:[out substringToIndex:[out rangeOfString:@"\n"].location + 1]];
        [elements removeAllObjects];
        [labels removeAllObjects];
        tree.nodes = 0; tree.full = NO;
        for (UIView *root in walked) OSWWalkViews(root, 0, &tree);
    }
    OSWTreeSnapshot *snapshot = [OSWTreeSnapshot new];
    snapshot.text = out;
    snapshot.elements = elements;
    snapshot.labels = labels;
    return snapshot;
}

#pragma mark - Capture

BOOL OSWWriteAtomically(NSData *data, NSString *path) {
    NSString *temp = [path stringByAppendingString:@".tmp"];
    if (![data writeToFile:temp options:0 error:nil]) return NO;
    return rename(temp.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
}

/// The scale to render `size` at: the screen's, at most `kMaxScale`, lowered until size.width * size.height * scale^2
/// is within `kMaxPixels`. 0 when it doesn't fit at scale 1.
static CGFloat OSWRenderScale(CGSize size, CGFloat preferred) {
    CGFloat scale = MIN(preferred > 0 && isfinite(preferred) ? preferred : 1, kMaxScale);
    double area = (double)size.width * (double)size.height;
    if (area > kMaxPixels) return 0;
    double fit = sqrt(kMaxPixels / area);
    return (CGFloat)MIN((double)scale, fit);
}

NSData *OSWRenderPNG(UIView *view) {
    if (!view) return nil;
    CGSize size = view.bounds.size;
    // A view with non-finite or empty bounds has nothing to capture, and a huge one must not reach the allocator.
    if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0) return nil;

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    CGFloat scale = OSWRenderScale(size, format.scale);
    if (scale <= 0) return nil;   // too big even at scale 1
    format.scale = scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [view drawViewHierarchyInRect:view.bounds afterScreenUpdates:YES];
    }];
    NSData *png = UIImagePNGRepresentation(image);
    return png.length > 0 ? png : nil;
}
