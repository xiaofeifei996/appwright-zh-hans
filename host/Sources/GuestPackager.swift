import Foundation
import EditRunKit

/// How guest bundle IDs are chosen. `fixed` reuses one ID per sample, so a rebuild replaces the installed
/// guest; `perBuild` appends `.b<N>`, which leaves one guest app per build.
enum BundleIdMode: String, Codable, CaseIterable, Sendable { case fixed, perBuild }

/// A compiled guest wrapped as `<Name>.app`: the source the runtime installs from.
struct GuestPackage: Codable, Sendable {
    let bundleId: String
    let bundleIdMode: BundleIdMode
    let buildNumber: Int
    let appName: String
    let appPath: String
    let milliseconds: Double
    /// The project's assets copied to the bundle root; nil for packages built before assets existed.
    var assets: PackagedAssets?

    /// The runtime installs a guest at `Documents/Applications/<bundleId>.app`.
    var installFolderName: String { bundleId + ".app" }
}

/// What to wrap: the `.app`/executable name (the module name), identity and display strings.
struct GuestSpec: Sendable {
    let name: String
    let bundleId: String
    let displayName: String
    let buildNumber: Int
    let target: RunConfig.Target
    /// `MinimumOSVersion`, from the one resolved deployment target.
    let minOS: String
    var bundleIdMode: BundleIdMode = .fixed

    /// The spike-2b sample path: `Hello.app`, `studio.blackpaw.guest.hello[.b<N>]`, `Hello #<N>`.
    init(sample config: RunConfig, buildNumber: Int, minOS: String) {
        let name = config.sample.rawValue.prefix(1).uppercased() + config.sample.rawValue.dropFirst()
        self.init(name: name,
                  bundleId: GuestPackager.bundleId(sample: config.sample, mode: config.bundleIdMode, buildNumber: buildNumber),
                  displayName: "\(name) #\(buildNumber)", buildNumber: buildNumber, target: config.target,
                  minOS: minOS, bundleIdMode: config.bundleIdMode)
    }

    init(name: String, bundleId: String, displayName: String, buildNumber: Int, target: RunConfig.Target,
         minOS: String, bundleIdMode: BundleIdMode = .fixed) {
        self.name = name; self.bundleId = bundleId; self.displayName = displayName
        self.buildNumber = buildNumber; self.target = target; self.minOS = minOS; self.bundleIdMode = bundleIdMode
    }
}

/// Builds the guest `.app` (executable + minimal Info.plist + the project's assets), in-process.
struct GuestPackager: Sendable {
    static let bundleIdPrefix = "studio.blackpaw.guest"

    static func bundleId(sample: RunConfig.Sample, mode: BundleIdMode, buildNumber: Int) -> String {
        let base = "\(bundleIdPrefix).\(sample.rawValue)"
        return mode == .fixed ? base : "\(base).b\(buildNumber)"
    }

    func package(executable: URL, spec: GuestSpec, assets: [(path: String, url: URL)] = [],
                 resourceBundles: [ResourceBundleSpec] = [], into directory: URL) throws -> GuestPackage {
        let clock = ContinuousClock()
        let start = clock.now
        let app = directory.appendingPathComponent("\(spec.name).app")
        let packaged = try GuestBundleAssembler.assemble(executable: executable, executableName: spec.name,
                                                         infoPlist: Self.infoPlist(spec: spec), assets: assets,
                                                         resourceBundles: resourceBundles, into: app)
        let elapsed = start.duration(to: clock.now)
        return GuestPackage(
            bundleId: spec.bundleId, bundleIdMode: spec.bundleIdMode, buildNumber: spec.buildNumber, appName: spec.name,
            appPath: app.path,
            milliseconds: Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15,
            assets: packaged)
    }

    static func infoPlist(spec: GuestSpec) -> [String: Any] {
        [
            "CFBundleIdentifier": spec.bundleId,
            "CFBundleExecutable": spec.name,
            "CFBundleName": spec.name,
            "CFBundleDisplayName": spec.displayName,
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": String(spec.buildNumber),
            "CFBundleSupportedPlatforms": [spec.target == .ios ? "iPhoneOS" : "iPhoneSimulator"],
            "MinimumOSVersion": spec.minOS,
            "LSRequiresIPhoneOS": true,
            "UIDeviceFamily": [1, 2],
            "UILaunchScreen": [String: Any](),
            // Plain HTTP to a server on the local network (a Komga on the LAN) works; to a public host it stays blocked.
            "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
        ]
    }
}
