#import <Foundation/Foundation.h>
#import "LCMachOUtils.h"
#import "utils.h"
@import UIKit;

// ondeviceswift P-06: trimmed to the signing and LiveProcess surface OnDeviceSwift uses. Store/AltStore,
// IPA archiving, JIT-less setup, multitask launch and the Swift UI bridge were removed. The cert comes
// from a host-injected provider instead of app-group defaults.

int dyld_get_program_sdk_version(void);
uint32_t dyld_get_sdk_version(const struct mach_header* mh);

NS_ASSUME_NONNULL_BEGIN

/// A signing certificate handed to LiveContainer by the host (p12 bytes plus its password).
@interface LCCertificate : NSObject
@property(nonatomic, readonly) NSData *p12Data;
@property(nonatomic, readonly) NSString *password;
- (instancetype)initWithP12Data:(NSData *)p12Data password:(NSString *)password NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

typedef LCCertificate * _Nullable (^LCCertificateProvider)(void);

@interface LCUtils : NSObject

/// Installs the host's certificate source. Also feeds LCSharedUtils.certificatePassword.
+ (void)setCertificateProvider:(nullable LCCertificateProvider)provider;
+ (nullable NSData *)certificateData;

+ (nullable NSProgress *)signAppBundleWithZSign:(NSURL *)path completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
+ (nullable NSProgress *)signFilesWithZSignWithURLs:(NSArray<NSURL*>*)urls completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;
+ (nullable NSString*)getCertTeamIdWithKeyData:(NSData*)keyData password:(NSString*)password;
+ (int)validateCertificateWithCompletionHandler:(void(^)(int status, NSDate * _Nullable expirationDate, NSString * _Nullable organizationalUnitName, NSString * _Nullable error))completionHandler;

+ (BOOL)isTXMScriptRequired;
+ (nullable NSString *)base64EncodedUniversalJITScript;

+ (nullable NSString *)liveProcessBundleIdentifier;
@end

NS_ASSUME_NONNULL_END

typedef NS_ENUM(NSInteger, GeneratedIconStyle){
    Original = -1,
    Light = 0,
    Dark = 1
};

// Implemented by vendor/LiveContainer/Shim/LCAppInfoStubs.m (P-08: icon generation not vendored).
@interface UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder;
@end
BOOL saveCGImage(CGImageRef image, NSURL *url);
CGImageRef loadCGImageFromURL(NSURL *url);
NSNumber *LCGetDefaultClassicMode(NSURL *appURL);
