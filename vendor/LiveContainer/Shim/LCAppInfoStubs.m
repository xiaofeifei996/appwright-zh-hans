// OnDeviceSwift shim (not upstream), PATCHES.md P-08.
// LCAppInfo.m references LiveContainer's icon generation (IconServices.m) and the classic-mode probe
// (OfflineClassicModeProbe.m). Neither is vendored and nothing on the OnDeviceSwift launch path calls
// them, so LCAppInfo.m stays unchanged and links against these inert stand-ins.
// SPDX-License-Identifier: AGPL-3.0-only
#import "../LiveContainerSwiftUI/Utilities/LCUtils.h"

@implementation UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL *)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder {
    return [UIImage systemImageNamed:@"app.dashed"];
}
@end

BOOL saveCGImage(CGImageRef image, NSURL *url) {
    return NO;
}

CGImageRef loadCGImageFromURL(NSURL *url) {
    return NULL;
}

NSNumber *LCGetDefaultClassicMode(NSURL *appURL) {
    return @0;
}
