#import "LCRuntimeHost.h"
#import "AppSceneViewController.h"
#import "LCMachOUtils.h"
#include <signal.h>
#include <stdlib.h>

// Globals defined in LiveContainerShared (LCBootstrap.m). LiveContainerMain sets them in a stock LC host.
extern NSString *lcAppUrlScheme;
extern NSUserDefaults *lcUserDefaults;
extern NSBundle *lcMainBundle;

@implementation ODSLCRuntime

+ (void)prepareHostWithURLScheme:(NSString *)urlScheme {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lcMainBundle = NSBundle.mainBundle;
        lcUserDefaults = NSUserDefaults.standardUserDefaults;
        lcAppUrlScheme = [urlScheme copy];
        // LCSharedUtils.findBundleWithBundleId resolves guests under $LC_HOME_PATH/Documents/Applications.
        setenv("LC_HOME_PATH", getenv("HOME"), 0);
    });
}

+ (BOOL)checkCodeSignatureAtPath:(NSString *)executablePath {
    return checkCodeSignature(executablePath.fileSystemRepresentation);
}

@end

@interface ODSGuestHostViewController () <AppSceneViewControllerDelegate>
@property(nonatomic) NSString *folderName;
@property(nonatomic) NSString *dataUUID;
@property(nonatomic) NSString *runId;
@property(nonatomic, nullable) NSNumber *shotAtMs;
@property(nonatomic) BOOL agentCheck;
@property(nonatomic) BOOL agentAccessibility;
@property(nonatomic, copy) void (^onStart)(int);
@property(nonatomic, copy) void (^onFirstScene)(void);
@property(nonatomic, copy) void (^onError)(NSString *);
@property(nonatomic, copy) void (^onExit)(void);
@property(nonatomic) AppSceneViewController *sceneVC;
@property(nonatomic) BOOL didReportEnd;
@property(nonatomic) BOOL didReportFirstScene;
@end

@implementation ODSGuestHostViewController

- (instancetype)initWithFolderName:(NSString *)folderName dataUUID:(NSString *)dataUUID runId:(NSString *)runId
                          shotAtMs:(NSNumber *)shotAtMs
                        agentCheck:(BOOL)agentCheck
                agentAccessibility:(BOOL)agentAccessibility
                           onStart:(void (^)(int))onStart onFirstScene:(void (^)(void))onFirstScene
                           onError:(void (^)(NSString *))onError onExit:(void (^)(void))onExit {
    self = [super initWithNibName:nil bundle:nil];
    _folderName = [folderName copy];
    _dataUUID = [dataUUID copy];
    _runId = [runId copy];
    _shotAtMs = [shotAtMs copy];
    _agentCheck = agentCheck;
    _agentAccessibility = agentAccessibility;
    _onStart = [onStart copy];
    _onFirstScene = [onFirstScene copy];
    _onError = [onError copy];
    _onExit = [onExit copy];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    // Starts the extension request now; returns nil (after reporting the error) if LiveProcess is missing.
    self.sceneVC = [[AppSceneViewController alloc] initWithBundleId:self.folderName dataUUID:self.dataUUID runId:self.runId shotAtMs:self.shotAtMs agentCheck:self.agentCheck agentAccessibility:self.agentAccessibility delegate:self];
    if (!self.sceneVC) return;
    [self addChildViewController:self.sceneVC];
    self.sceneVC.view.frame = self.view.bounds;
    self.sceneVC.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.sceneVC.view];
    [self.sceneVC didMoveToParentViewController:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // AppSceneViewController drops its delegate whenever it leaves a window ("Back to editor").
    self.sceneVC.delegate = self;
}

- (int)pid { return self.sceneVC.pid; }
- (BOOL)isRunning { return self.sceneVC.isAppRunning; }

- (void)terminate { [self.sceneVC terminate]; }

- (void)killNow {
    if (!self.sceneVC.isAppRunning) return;
    NSExtension *extension = [self.sceneVC valueForKey:@"extension"];
    [extension _kill:SIGKILL];
}

#pragma mark AppSceneViewControllerDelegate

- (void)appSceneVC:(AppSceneViewController *)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (error) {
            [vc appTerminationCleanUp];
            [self reportEnd:^{ self.onError(error.localizedDescription ?: @"Guest failed to start"); }];
        } else {
            self.onStart(vc.pid);
        }
    });
}

- (void)appSceneVCAppDidExit:(AppSceneViewController *)vc {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reportEnd:^{ self.onExit(); }];
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    [self applySettingsFrom:vc.presenter.scene.settings.mutableCopy];
    if (!self.didReportFirstScene) {
        self.didReportFirstScene = YES;
        self.onFirstScene();
    }
}

- (void)appSceneVC:(AppSceneViewController *)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)settings
 transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    [self applySettingsFrom:settings];
}

// Full-size scene, following the host's orientation and appearance (upstream DecoratedAppSceneViewController, maximized).
- (void)applySettingsFrom:(UIMutableApplicationSceneSettings *)base {
    CGSize size = self.view.bounds.size;
    [self.sceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = base.userInterfaceStyle;
        settings.interfaceOrientation = base.interfaceOrientation;
        settings.deviceOrientation = base.deviceOrientation;
        settings.foreground = YES;
        settings.frame = UIInterfaceOrientationIsLandscape(base.interfaceOrientation)
            ? CGRectMake(0, 0, size.height, size.width) : CGRectMake(0, 0, size.width, size.height);
    }];
}

- (void)reportEnd:(void (^)(void))report {
    if (self.didReportEnd) return;
    self.didReportEnd = YES;
    report();
}

@end
