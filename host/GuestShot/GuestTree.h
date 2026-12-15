// ondeviceswift P-10/P-11: the guest's element walk, shared by the screenshot (GuestShot.m) and the agent's steps
// (GuestAct.m). Main thread only. Compiled into LiveContainerShared (host/project.yml).
#ifndef GuestTree_h
#define GuestTree_h

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The most nodes one walk visits; also the highest element id + 1 (`AgentRunSteps.idRange` on the host).
extern const NSUInteger OSWTreeMaxNodes;

/// One walk of the screen: the `tree.txt` text and the listed elements in id order.
@interface OSWTreeSnapshot : NSObject
/// `screen <w>x<h>` then one line per element, `<indent>[n] Type "label"[ = "value"] x,y,w,h[ control]`, capped at
/// 4 KB on whole lines. Elements past the cap still get their numbers, so `elements` matches what an id names.
@property (nonatomic, readonly) NSString *text;
/// The listed elements (views or accessibility elements), indexed by id.
@property (nonatomic, readonly) NSArray<NSObject *> *elements;
/// Each element's cleaned label as the line shows it ("" for none), indexed by id.
@property (nonatomic, readonly) NSArray<NSString *> *labels;
@end

/// Walks `roots` (back to front). When a visible view in them has `accessibilityViewIsModal` (an alert, a modal sheet),
/// only the frontmost such subtree is listed, as VoiceOver does. Falls back to plain UIKit views when accessibility
/// yields nothing.
OSWTreeSnapshot *OSWTreeWalk(NSArray<UIView *> *roots);

/// The visible windows of every connected scene, ordered by window level (back to front), without the keyboard's.
NSArray<UIView *> *OSWDefaultRoots(void);

/// The key window of the first scene that has one, else the first window; nil with no scene.
UIWindow *_Nullable OSWKeyWindow(void);

/// A label as the tree shows it: one line, `"` replaced by `'`, at most 80 characters plus `…`.
NSString *OSWClean(NSString *_Nullable text);

/// `view` drawn to PNG within the capture's size limits; nil when there is nothing to draw or it doesn't fit.
NSData *_Nullable OSWRenderPNG(UIView *_Nullable view);

/// Writes `<path>.tmp`, then renames it to `path`: readers never see a partial file.
BOOL OSWWriteAtomically(NSData *data, NSString *path);

NS_ASSUME_NONNULL_END

#endif
