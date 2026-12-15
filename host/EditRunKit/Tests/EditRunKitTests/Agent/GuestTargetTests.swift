import Testing
import Foundation
@testable import EditRunKit

private func os(_ major: Int, _ minor: Int, _ patch: Int = 0) -> OperatingSystemVersion {
    OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
}

@Suite struct GuestTargetTests {
    @Test func aPhoneNewerThanTheSDKResolvesToTheSDK() {
        #expect(GuestTarget.minimumOS(deviceOS: os(28, 0), sdkVersion: "27.2") == "27.2")
    }

    @Test func aPhoneOlderThanTheSDKResolvesToThePhone() {
        #expect(GuestTarget.minimumOS(deviceOS: os(26, 4), sdkVersion: "27.2") == "26.4")
    }

    @Test func equalVersionsResolveToThatVersion() {
        #expect(GuestTarget.minimumOS(deviceOS: os(27, 2), sdkVersion: "27.2") == "27.2")
    }

    @Test func patchVersionsAreDropped() {
        #expect(GuestTarget.minimumOS(deviceOS: os(27, 2, 1), sdkVersion: "27.2.1") == "27.2")
    }

    @Test func versionsCompareNumerically() {
        #expect(GuestTarget.minimumOS(deviceOS: os(27, 9), sdkVersion: "27.10") == "27.9")
        #expect(GuestTarget.minimumOS(deviceOS: os(27, 10), sdkVersion: "27.9") == "27.9")
    }

    @Test(arguments: [nil, "bundled", "", "x.y", "27.x"] as [String?])
    func anUnreadableSDKVersionFallsBackToThePhone(_ sdk: String?) {
        #expect(GuestTarget.minimumOS(deviceOS: os(27, 2), sdkVersion: sdk) == "27.2")
    }

    @Test func aSimulatorRuntimeWithABundledSDKResolvesToTheRuntime() {
        let r = GuestTarget.resolve(platform: .simulator, deviceOS: os(27, 2), sdkVersion: nil)
        #expect(r.minOS == "27.2")
        #expect(r.sdkVersion == "27.2")
        #expect(r.source == .simulator)
        #expect(r.label == "27.2 (Simulator)")
    }

    @Test func aDeviceBuildNamesThePhoneAsTheSource() {
        let r = GuestTarget.resolve(platform: .device, deviceOS: os(26, 4), sdkVersion: "27.2")
        #expect(r.minOS == "26.4")
        #expect(r.sdkVersion == "27.2")
        #expect(r.label == "26.4 (this iPhone)")
    }

    @Test func aNewerPhoneThanTheSDKNamesTheSDKAsTheSource() {
        let r = GuestTarget.resolve(platform: .device, deviceOS: os(28, 0), sdkVersion: "27.2")
        #expect(r == GuestTarget.Resolved(minOS: "27.2", sdkVersion: "27.2", source: .sdk))
    }
}

@Suite struct SDKVersionReadTests {
    private func sdk(settings: String?) throws -> TempDir {
        let dir = try TempDir("sdkversion")
        if let settings { try settings.write(to: dir.url.appendingPathComponent("SDKSettings.json"), atomically: true, encoding: .utf8) }
        return dir
    }

    @Test func readsVersionFromSDKSettings() throws {
        let dir = try sdk(settings: #"{"Version":"27.2","CanonicalName":"iphoneos27.2"}"#)
        #expect(SDKLocator.sdkVersion(at: dir.url) == "27.2")
    }

    @Test func aMissingFileGivesNil() throws {
        #expect(SDKLocator.sdkVersion(at: try sdk(settings: nil).url) == nil)
    }

    @Test(arguments: ["not json", #"{"Version":27}"#, #"{"Other":"1"}"#, #"{"Version":""}"#])
    func aCorruptOrIncompleteFileGivesNil(_ text: String) throws {
        #expect(SDKLocator.sdkVersion(at: try sdk(settings: text).url) == nil)
    }

    @Test func aBundledSDKReportsItsSettingsVersion() throws {
        let resources = try TempDir("bundle")
        let bundled = resources.url.appendingPathComponent("SDK/iphonesimulator")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try #"{"Version":"27.2"}"#.write(to: bundled.appendingPathComponent("SDKSettings.json"), atomically: true, encoding: .utf8)
        let locator = SDKLocator(sdkRoot: resources.url.appendingPathComponent("none"), bundleResources: resources.url, catalog: SDKCatalog.Catalog(pins: []))
        #expect(locator.sdkVersion(for: "iphonesimulator") == "27.2")
        #expect(locator.sdkVersion(for: "iphoneos") == nil)
    }
}
