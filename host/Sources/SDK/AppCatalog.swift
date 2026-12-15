import EditRunKit
import Foundation

/// The app's SDK catalog, built once and read by every consumer (locator, library, build path), so a DEBUG-only
/// entry can't be missing from one of them.
enum AppCatalog {
    static let fakePinFlag = "-fake-sdk-pin"
    static let fakePinVersion = "27.1"
    static let fakePinResource = "iphoneos-27.1-fake"

    static let shared: SDKCatalog.Catalog = make(arguments: DebugLaunch.arguments, bundleResources: Bundle.main.resourceURL)

    /// The bundled catalog; with `-fake-sdk-pin` (DEBUG) a second entry whose index `bundle-resources.sh` wrote.
    static func make(arguments: [String], bundleResources: URL?) -> SDKCatalog.Catalog {
        #if DEBUG
        if arguments.contains(fakePinFlag), let bundleResources,
           let data = try? Data(contentsOf: bundleResources.appendingPathComponent("SDKIndex/\(fakePinResource).json")) {
            let fake = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: fakePinVersion,
                                      indexSHA256: MachOHash.sha256Hex(of: data), resourceName: fakePinResource)
            let catalog = SDKCatalog.Catalog(pins: SDKCatalog.Catalog.bundled.pins + [fake])
            NSLog("fake-sdk-pin: catalog lists \(catalog.pins(sdkName: "iphoneos").count) iphoneos SDKs: \(catalog.pins(sdkName: "iphoneos").map(\.sdkVersion))")
            return catalog
        }
        #endif
        return .bundled
    }

    /// What new projects use now: the stored choice, else the newest installed SDK, else the newest cataloged.
    static func defaultSDKVersion() -> String {
        let locator = BuildPaths.live().sdks
        let installed = locator.installedVersions(sdkName: "iphoneos")
        return SDKDefaults(storage: .standard, catalog: shared).current(installed: installed) ?? BuildSettings.legacySDKVersion
    }
}
