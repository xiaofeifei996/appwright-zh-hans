import Foundation

public enum SDKDefaultsError: Error, Equatable, Sendable {
    case notInstalled(String)
}

/// The global default iOS SDK, used for new projects. Always an installed version when one exists:
/// the chosen one, else the newest installed, else (nothing installed) the newest the catalog lists.
public struct SDKDefaults {
    static let storageKey = "defaultIOSSDKVersion"

    private let storage: UserDefaults
    private let catalog: SDKCatalog.Catalog
    private let sdkName: String

    public init(storage: UserDefaults, catalog: SDKCatalog.Catalog, sdkName: String = "iphoneos") {
        self.storage = storage
        self.catalog = catalog
        self.sdkName = sdkName
    }

    /// Pure resolution. `installed` is the installed versions in any order. Nil only when the catalog is empty too.
    public static func effectiveDefault(stored: String?, installed: [String], catalog: SDKCatalog.Catalog, sdkName: String = "iphoneos") -> String? {
        if let stored, installed.contains(stored) { return stored }
        let newestInstalled = installed.max { $0.compare($1, options: .numeric) == .orderedAscending }
        return newestInstalled ?? catalog.newest(sdkName: sdkName)?.sdkVersion
    }

    /// The version last chosen, installed or not.
    public var stored: String? { storage.string(forKey: Self.storageKey) }

    public func current(installed: [String]) -> String? {
        Self.effectiveDefault(stored: stored, installed: installed, catalog: catalog, sdkName: sdkName)
    }

    /// Remembers `version` as the default. Only an installed version can be the default.
    public func setDefault(_ version: String, installed: [String]) throws(SDKDefaultsError) {
        guard installed.contains(version) else { throw SDKDefaultsError.notInstalled(version) }
        storage.set(version, forKey: Self.storageKey)
    }
}
