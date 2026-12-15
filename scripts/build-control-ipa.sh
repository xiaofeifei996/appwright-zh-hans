#!/bin/bash
# Build a CONTROL guest IPA with Apple's own toolchain (swiftc, iphoneos arm64)
# from samples/app.swift, to separate LiveContainer/device problems from
# problems with our in-app toolchain output. Output: work/dist/control-app-xcode.ipa
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/work/control"; STAGE="$OUT/Payload/Control.app"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
rm -rf "$OUT"; mkdir -p "$STAGE" "$ROOT/work/dist"
xcrun --sdk iphoneos swiftc -parse-as-library -O -module-name Control \
  -target arm64-apple-ios17.0 -sdk "$SDK" "$ROOT/samples/app.swift" -o "$STAGE/Control"
cat > "$STAGE/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleDisplayName</key><string>Control</string>
<key>CFBundleExecutable</key><string>Control</string>
<key>CFBundleIdentifier</key><string>studio.blackpaw.control.app</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>Control</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>DTPlatformName</key><string>iphoneos</string>
<key>DTSDKName</key><string>iphoneos27.2</string>
<key>MinimumOSVersion</key><string>17.0</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PL
codesign -f -s - "$STAGE"
(cd "$OUT" && rm -f "$ROOT/work/dist/control-app-xcode.ipa" && zip -qry "$ROOT/work/dist/control-app-xcode.ipa" Payload)
ls -l "$ROOT/work/dist/control-app-xcode.ipa"; shasum -a 256 "$ROOT/work/dist/control-app-xcode.ipa"
