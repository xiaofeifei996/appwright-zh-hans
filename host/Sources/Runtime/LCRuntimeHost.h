// Appwright ↔ vendored LiveContainer runtime (vendor/LiveContainer). A clean ObjC surface for Swift:
// the private UIKit/FrontBoard declarations AppSceneViewController needs stay in LCRuntimeHost.m.
@import UIKit;

NS_ASSUME_NONNULL_BEGIN

/// Process-wide setup LiveContainer's own `LiveContainerMain` would have done in a stock LC host.
@interface ODSLCRuntime : NSObject
/// Sets LC's host globals (main bundle, defaults, URL scheme) and `LC_HOME_PATH` = `$HOME`. Idempotent.
+ (void)prepareHostWithURLScheme:(NSString *)urlScheme;
/// `checkCodeSignature` on `executablePath`: whether the kernel accepts the current signature.
+ (BOOL)checkCodeSignatureAtPath:(NSString *)executablePath;
@end

/// Hosts one guest: starts it in our LiveProcess extension and shows its scene full size.
/// Callbacks run on the main queue. Exactly one of onError (launch failed) or onExit follows a launch.
@interface ODSGuestHostViewController : UIViewController
- (instancetype)initWithFolderName:(NSString *)folderName
                          dataUUID:(NSString *)dataUUID
                             runId:(NSString *)runId
                          shotAtMs:(nullable NSNumber *)shotAtMs
                        agentCheck:(BOOL)agentCheck
                agentAccessibility:(BOOL)agentAccessibility
                           onStart:(void (^)(int pid))onStart
                      onFirstScene:(void (^)(void))onFirstScene
                           onError:(void (^)(NSString *message))onError
                            onExit:(void (^)(void))onExit NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property(nonatomic, readonly) int pid;
@property(nonatomic, readonly) BOOL isRunning;
/// SIGTERM, then SIGKILL after 3 s (LiveContainer's terminate).
- (void)terminate;
/// Immediate SIGKILL of the guest process.
- (void)killNow;
@end

NS_ASSUME_NONNULL_END
