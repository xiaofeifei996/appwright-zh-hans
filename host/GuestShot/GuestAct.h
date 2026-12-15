// ondeviceswift P-11: the guest performs the agent's `run` steps on itself (docs/specs/2026-12-07-agent-drives-app.md).
//
// Accessibility activation and UIControl actions only, on the main thread, in-process: no touch synthesis. Compiled
// into LiveContainerShared (host/project.yml); GuestShot.m's request scan calls it for `req-<uuid>.act`, and the
// simulator stub guest calls it directly with its own context.
#ifndef GuestAct_h
#define GuestAct_h

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Where the steps act: the views to walk and act in, the controller whose chain `back` may pop or dismiss, and the
/// view a `shot` draws. Every action stays inside these, so a stub guest hosted in another app can't reach its host.
@interface OSWActContext : NSObject
@property (nonatomic, copy) NSArray<UIView *> *_Nonnull (^roots)(void);
@property (nonatomic, copy) UIViewController *_Nullable (^topController)(void);
@property (nonatomic, copy) UIView *_Nullable (^shotView)(void);
/// Every scene's windows, the key window's root controller and the key window.
+ (instancetype)defaultContext;
@end

/// The most steps one request carries: the agent's 8 plus the host's trailing `shot`.
extern const NSUInteger OSWActMaxSteps;

/// Main thread. Reads `<dir>/req-<token>.act` (a JSON array of steps, at most 16 KB, re-checked against the host's
/// caps) and runs the steps one at a time on the main queue without spinning the run loop. Before each step it walks
/// the tree afresh and resolves the step's `[n]` id and label (`osw_resolve`); after an action it waits for the tree to
/// settle (two equal walks 50 ms apart, at most 500 ms). Each step's answer is `<dir>/req-<token>-<i>.json`,
/// `{"status": "ok"|"stale"|"notFound"|"noEffect", "tree": "<tree.txt text>"}` (plus `"noShot": true` when a `shot`
/// couldn't be drawn), renamed into place; a drawn `shot` then
/// writes `req-<token>-<i>.png`, last. A malformed request answers nothing. `done` runs on the main queue when the
/// sequence ends. `context` nil means `+defaultContext`.
void osw_act_handle(NSString *dir, NSString *token, OSWActContext *_Nullable context, void (^_Nullable done)(void));

/// Turns on application accessibility in this process, so SwiftUI builds the elements the steps name (it does so only
/// while an assistive client asks, as under VoiceOver). Private: `_AXSApplicationAccessibilitySetEnabled`, resolved with
/// dlsym; does nothing if it is missing. Called only for agent check runs that drive steps or take a screenshot (the
/// launch's `oswAgentAccessibility`), never for the user's runs; exported apps have no hook to call it. Once per process.
void osw_act_enable_accessibility(void);

NS_ASSUME_NONNULL_END

#endif
