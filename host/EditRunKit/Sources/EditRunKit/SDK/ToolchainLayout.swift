import Foundation

public enum BuildPlatform: Sendable {
    case device, simulator

    public var sdkName: String { self == .device ? "iphoneos" : "iphonesimulator" }
}

/// Where the toolchain's inputs live: the bundled resource dir and plugins, and the SDKs the
/// locator resolves (the device SDK is downloaded; the simulator SDK is bundled in dev builds).
public struct ToolchainLayout: Sendable {
    public let resources: URL
    public let frameworks: URL
    public let sdks: SDKLocator

    public init(resources: URL, frameworks: URL, sdks: SDKLocator) {
        self.resources = resources
        self.frameworks = frameworks
        self.sdks = sdks
    }

    /// The SDK for a platform. On device `projectSDK` picks the version (nil: the newest installed); the simulator
    /// SDK is bundled and has no versions, so it ignores it.
    public func sdkPath(for platform: BuildPlatform, projectSDK: String? = nil) throws -> String {
        guard platform == .device, let projectSDK else { return try sdks.sdkPath(for: platform.sdkName) }
        return try sdks.sdkPath(sdkName: platform.sdkName, version: projectSDK)
    }

    /// The deployment target for this platform: the phone's iOS (the runtime's on the simulator), capped at the
    /// installed SDK. `deviceOS` is passed in so the one resolution feeds the triple, link, plist and prompt.
    public func resolveTarget(platform: BuildPlatform, deviceOS: OperatingSystemVersion,
                              projectSDK: String? = nil) -> GuestTarget.Resolved {
        let installed = platform == .device && projectSDK != nil
            ? sdks.sdkVersion(sdkName: platform.sdkName, version: projectSDK ?? "")
            : sdks.sdkVersion(for: platform.sdkName)
        return GuestTarget.resolve(platform: platform, deviceOS: deviceOS, sdkVersion: installed)
    }

    /// The compile and link environment; throws `SDKLocatorError.notInstalled` without the SDK.
    public func environment(platform: BuildPlatform, minOS: String, sdkVersion: String, projectSDK: String? = nil,
                            moduleCache: URL, compilerID: String) throws -> BuildEnvironment {
        let device = platform == .device
        let res = resources.appendingPathComponent("ResourceDir").path
        return BuildEnvironment(
            triple: device ? "arm64-apple-ios\(minOS)" : "arm64-apple-ios\(minOS)-simulator",
            sdk: try sdkPath(for: platform, projectSDK: projectSDK), resourceDir: res, moduleCachePath: moduleCache.path,
            pluginServerPath: frameworks.appendingPathComponent("libSwiftInProcPluginServer.dylib").path,
            pluginPath: frameworks.path, linkPlatform: device ? "ios" : "ios-simulator", minOS: minOS, sdkVersion: sdkVersion,
            clangRuntime: "\(res)/\(device ? "libclang_rt.ios.a" : "libclang_rt.iossim.a")", compilerID: compilerID)
    }
}
