import Foundation
import Testing
@testable import EditRunKit

/// The locator reports each cataloged version of a device SDK on its own.
@Suite struct SDKLocatorTests {
    private let dir: TempDir
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }
    private var bundle: URL { dir.url.appendingPathComponent("App.app") }

    init() throws { dir = try TempDir("locator") }

    private static func sha(_ c: Character) -> String { String(repeating: c, count: 64) }
    private static func pin(_ version: String, sha: Character = "a") -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: Self.sha(sha), resourceName: "iphoneos-\(version)")
    }

    private func locator(_ pins: [SDKCatalog.Pin]) -> SDKLocator {
        SDKLocator(sdkRoot: sdkRoot, bundleResources: bundle, catalog: SDKCatalog.Catalog(pins: pins))
    }

    @discardableResult
    private func install(_ version: String, sha: Character = "a", directory: String? = nil, bytes: Int = 7) throws -> URL {
        let url = sdkRoot.appendingPathComponent(directory ?? "iphoneos-\(version)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let manifest = SDKManifest(sdkName: "iphoneos", sdkVersion: version, indexSHA256: Self.sha(sha), files: 1, installedBytes: bytes)
        try JSONEncoder().encode(manifest).write(to: url.appendingPathComponent(StagingArea.manifestName))
        return sdkRoot.appendingPathComponent(directory ?? "iphoneos-\(version)")  // after creation, so it carries the directory slash the locator's URL has
    }

    private func bundledSDK(_ name: String, settingsVersion: String?) throws {
        let url = bundle.appendingPathComponent("SDK/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let settingsVersion { try #"{"Version":"\#(settingsVersion)"}"#.write(to: url.appendingPathComponent("SDKSettings.json"), atomically: true, encoding: .utf8) }
    }

    @Test func twoInstalledVersionsEachReportInstalledAtTheirOwnPath() throws {
        let a = try install("27.2"), b = try install("27.3")
        let locator = locator([Self.pin("27.3"), Self.pin("27.2")])
        #expect(locator.status(sdkName: "iphoneos", version: "27.2") == .installed(a, version: "27.2", bytes: 7))
        #expect(locator.status(sdkName: "iphoneos", version: "27.3") == .installed(b, version: "27.3", bytes: 7))
        #expect(try locator.sdkPath(sdkName: "iphoneos", version: "27.3") == b.path)
        #expect(locator.sdkVersion(sdkName: "iphoneos", version: "27.2") == "27.2")
    }

    @Test func oneInstalledAndOneMissingReportPerVersion() throws {
        try install("27.2")
        let locator = locator([Self.pin("27.3"), Self.pin("27.2")])
        #expect(locator.status(sdkName: "iphoneos", version: "27.3") == .missing)
        #expect(throws: SDKLocatorError.notInstalled("iphoneos")) { try locator.sdkPath(sdkName: "iphoneos", version: "27.3") }
        #expect(locator.sdkVersion(sdkName: "iphoneos", version: "27.3") == nil)
        #expect(locator.installedVersions(sdkName: "iphoneos") == ["27.2"])
    }

    @Test func aHashMismatchIsOutdatedAndNotListedAsInstalled() throws {
        try install("27.2", sha: "b")
        let locator = locator([Self.pin("27.2", sha: "a")])
        #expect(locator.status(sdkName: "iphoneos", version: "27.2") == .outdated(version: "27.2"))
        #expect(locator.installedVersions(sdkName: "iphoneos").isEmpty)
    }

    @Test func anUncatalogedDirectoryIsNeitherListedNorReportedInstalled() throws {
        try install("27.2")
        try install("26.0")
        let locator = locator([Self.pin("27.2")])
        #expect(locator.installedVersions(sdkName: "iphoneos") == ["27.2"])
        #expect(locator.status(sdkName: "iphoneos", version: "26.0") == .missing)
    }

    @Test func installedVersionsAreNewestFirstNumerically() throws {
        for v in ["27.9", "27.10", "26.4"] { try install(v) }
        let locator = locator([Self.pin("26.4"), Self.pin("27.9"), Self.pin("27.10")])
        #expect(locator.installedVersions(sdkName: "iphoneos") == ["27.10", "27.9", "26.4"])
    }

    @Test func aDirectoryWhoseManifestNamesAnotherVersionDoesNotCountForItsName() throws {
        try install("27.3", directory: "iphoneos-27.2")
        #expect(locator([Self.pin("27.2"), Self.pin("27.3")]).installedVersions(sdkName: "iphoneos").isEmpty)
    }

    @Test func theBundledDeviceSDKCountsForTheVersionItsSettingsDeclare() throws {
        try bundledSDK("iphoneos", settingsVersion: "27.3")
        let locator = locator([Self.pin("27.3"), Self.pin("27.2")])
        let path = bundle.appendingPathComponent("SDK/iphoneos")
        #expect(locator.status(sdkName: "iphoneos", version: "27.3") == .installed(path, version: SDKLocator.bundledVersion, bytes: 0))
        #expect(locator.status(sdkName: "iphoneos", version: "27.2") == .missing)
        #expect(locator.sdkVersion(sdkName: "iphoneos", version: "27.3") == "27.3")
        #expect(locator.installedVersions(sdkName: "iphoneos") == ["27.3"])
    }

    @Test func aBundledDeviceSDKWithoutSettingsCountsForTheNewestCatalogedVersion() throws {
        try bundledSDK("iphoneos", settingsVersion: nil)
        let locator = locator([Self.pin("27.3"), Self.pin("27.2")])
        #expect(locator.installedVersions(sdkName: "iphoneos") == ["27.3"])
    }

    @Test func aDownloadedSDKWinsOverTheBundledOneOfTheSameVersion() throws {
        try bundledSDK("iphoneos", settingsVersion: "27.2")
        let downloaded = try install("27.2")
        #expect(locator([Self.pin("27.2")]).status(sdkName: "iphoneos", version: "27.2") == .installed(downloaded, version: "27.2", bytes: 7))
    }

    @Test func theSimulatorSDKIsUnchangedAndIgnoresTheVersion() throws {
        try bundledSDK("iphonesimulator", settingsVersion: "27.2")
        let locator = locator([Self.pin("27.2")])
        let path = bundle.appendingPathComponent("SDK/iphonesimulator")
        #expect(locator.status(sdkName: "iphonesimulator", version: "27.2") == .installed(path, version: SDKLocator.bundledVersion, bytes: 0))
        #expect(locator.status(for: "iphonesimulator") == .installed(path, version: SDKLocator.bundledVersion, bytes: 0))
        #expect(try locator.sdkPath(for: "iphonesimulator") == path.path)
        #expect(locator.sdkVersion(for: "iphonesimulator") == "27.2")
    }

    @Test func theUnversionedLookupFollowsTheNewestInstalledVersion() throws {
        let older = try install("27.2")
        let locator = locator([Self.pin("27.3"), Self.pin("27.2")])
        #expect(locator.status(for: "iphoneos") == .installed(older, version: "27.2", bytes: 7))
        #expect(locator.status(for: "iphonesimulator") == .missing)
        let newer = try install("27.3")
        #expect(try locator.sdkPath(for: "iphoneos") == newer.path)
        #expect(locator.sdkVersion(for: "iphoneos") == "27.3")
    }

    @Test func theUnversionedLookupReportsMissingWhenNothingIsInstalled() {
        #expect(locator([Self.pin("27.2")]).status(for: "iphoneos") == .missing)
    }
}
