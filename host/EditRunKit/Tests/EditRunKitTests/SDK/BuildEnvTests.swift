import Foundation
import Testing
@testable import EditRunKit

/// Builds read the SDK path from the locator: the downloaded device SDK, else a bundled one.
@Suite struct BuildEnvTests {
    private let dir: TempDir
    private let pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: String(repeating: "a", count: 64), resourceName: "x")
    private var resources: URL { dir.url.appendingPathComponent("App.app") }
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }

    private static let minOS = "26.1"

    init() throws { dir = try TempDir("buildenv") }

    private func layout() -> ToolchainLayout {
        ToolchainLayout(resources: resources, frameworks: resources.appendingPathComponent("Frameworks"),
                        sdks: SDKLocator(sdkRoot: sdkRoot, bundleResources: resources, catalog: SDKCatalog.Catalog(pins: [pin])))
    }

    private func environment(_ platform: BuildPlatform) throws -> BuildEnvironment {
        try layout().environment(platform: platform, minOS: Self.minOS, sdkVersion: "99.0",
                                 moduleCache: dir.url.appendingPathComponent("MC"), compilerID: "c")
    }

    private func installDeviceSDK() throws -> URL {
        let installed = sdkRoot.appendingPathComponent("iphoneos-99.0")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let manifest = SDKManifest(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: pin.indexSHA256, files: 1, installedBytes: 1)
        try JSONEncoder().encode(manifest).write(to: installed.appendingPathComponent(StagingArea.manifestName))
        return installed
    }

    @Test func sdkPathComesFromLocator() throws {
        let installed = try installDeviceSDK()
        let env = try environment(.device)
        #expect(env.sdk == installed.path)
        #expect(env.triple == "arm64-apple-ios\(Self.minOS)")
        #expect(env.resourceDir == resources.appendingPathComponent("ResourceDir").path)
    }

    @Test func aDeviceBuildWithoutTheSDKThrowsNotInstalled() {
        #expect(throws: SDKLocatorError.notInstalled("iphoneos")) { try environment(.device) }
    }

    @Test func simulatorBuildsUseTheBundledSimulatorSDK() throws {
        let bundled = resources.appendingPathComponent("SDK/iphonesimulator")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        let env = try environment(.simulator)
        #expect(env.sdk == bundled.path)
        #expect(env.triple == "arm64-apple-ios\(Self.minOS)-simulator")
        #expect(env.clangRuntime.hasSuffix("libclang_rt.iossim.a"))
    }

    @Test func theResolvedTargetCapsThePhoneAtTheDownloadedSDK() throws {
        _ = try installDeviceSDK()
        let newer = layout().resolveTarget(platform: .device, deviceOS: OperatingSystemVersion(majorVersion: 120, minorVersion: 0, patchVersion: 0))
        #expect(newer == GuestTarget.Resolved(minOS: "99.0", sdkVersion: "99.0", source: .sdk))
        let older = layout().resolveTarget(platform: .device, deviceOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 1))
        #expect(older == GuestTarget.Resolved(minOS: "26.4", sdkVersion: "99.0", source: .thisDevice))
    }

    @Test func theSimulatorTargetReadsTheBundledSDKSettings() throws {
        let bundled = resources.appendingPathComponent("SDK/iphonesimulator")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try #"{"Version":"27.2"}"#.write(to: bundled.appendingPathComponent("SDKSettings.json"), atomically: true, encoding: .utf8)
        let target = layout().resolveTarget(platform: .simulator, deviceOS: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0))
        #expect(target == GuestTarget.Resolved(minOS: "27.2", sdkVersion: "27.2", source: .simulator))
    }

    // MARK: several SDKs side by side

    private func twoVersionLayout() throws -> (ToolchainLayout, URL, URL) {
        let pins = ["99.0", "99.1"].map {
            SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: $0, indexSHA256: String(repeating: "b", count: 64), resourceName: "x-\($0)")
        }
        var dirs: [URL] = []
        for pin in pins {
            let installed = sdkRoot.appendingPathComponent("iphoneos-\(pin.sdkVersion)")
            try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
            let manifest = SDKManifest(sdkName: "iphoneos", sdkVersion: pin.sdkVersion, indexSHA256: pin.indexSHA256, files: 1, installedBytes: 1)
            try JSONEncoder().encode(manifest).write(to: installed.appendingPathComponent(StagingArea.manifestName))
            dirs.append(installed)
        }
        let layout = ToolchainLayout(resources: resources, frameworks: resources.appendingPathComponent("Frameworks"),
                                     sdks: SDKLocator(sdkRoot: sdkRoot, bundleResources: resources, catalog: SDKCatalog.Catalog(pins: pins)))
        return (layout, dirs[0], dirs[1])
    }

    @Test func theProjectsVersionPicksItsSDKEvenWhenANewerOneIsInstalled() throws {
        let (layout, old, _) = try twoVersionLayout()
        let env = try layout.environment(platform: .device, minOS: Self.minOS, sdkVersion: "99.0", projectSDK: "99.0",
                                         moduleCache: dir.url.appendingPathComponent("MC"), compilerID: "c")
        #expect(env.sdk == old.path)
    }

    @Test func aProjectVersionThatIsNotInstalledThrows() throws {
        let (layout, _, _) = try twoVersionLayout()
        #expect(throws: SDKLocatorError.notInstalled("iphoneos")) {
            try layout.environment(platform: .device, minOS: Self.minOS, sdkVersion: "98.0", projectSDK: "98.0",
                                   moduleCache: dir.url.appendingPathComponent("MC"), compilerID: "c")
        }
    }

    @Test func theResolvedTargetCapsAtTheProjectsSDK() throws {
        let (layout, _, _) = try twoVersionLayout()
        let phone = OperatingSystemVersion(majorVersion: 120, minorVersion: 0, patchVersion: 0)
        #expect(layout.resolveTarget(platform: .device, deviceOS: phone, projectSDK: "99.0").sdkVersion == "99.0")
        #expect(layout.resolveTarget(platform: .device, deviceOS: phone, projectSDK: "99.1").sdkVersion == "99.1")
    }

    @Test func theSimulatorIgnoresTheProjectsSDK() throws {
        let bundled = resources.appendingPathComponent("SDK/iphonesimulator")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        let env = try layout().environment(platform: .simulator, minOS: Self.minOS, sdkVersion: "99.0", projectSDK: "12.3",
                                           moduleCache: dir.url.appendingPathComponent("MC"), compilerID: "c")
        #expect(env.sdk == bundled.path)
    }
}
