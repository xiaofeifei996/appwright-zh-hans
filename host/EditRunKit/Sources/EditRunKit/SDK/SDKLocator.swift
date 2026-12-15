import Foundation

public enum SDKLocatorError: Error, Equatable, Sendable {
    case notInstalled(String)
}

/// Where each SDK lives. A device SDK comes from `Application Support/SDK/<name>-<version>` when its
/// manifest matches that version's cataloged index, else from a bundled `SDK/<name>` (dev builds only)
/// for the `Version` its `SDKSettings.json` declares. Each cataloged version is reported on its own, so
/// several can be installed side by side. Names the catalog doesn't list (the simulator SDK) always come
/// from the bundle.
public struct SDKLocator: Sendable {
    public enum Status: Equatable, Sendable {
        case installed(URL, version: String, bytes: Int)
        /// The version's directory holds an SDK that no longer matches the cataloged index.
        case outdated(version: String)
        case missing
    }

    public static let bundledVersion = "bundled"

    public let sdkRoot: URL
    public let bundleResources: URL
    private let catalog: SDKCatalog.Catalog

    public init(sdkRoot: URL, bundleResources: URL, catalog: SDKCatalog.Catalog = .bundled) {
        self.sdkRoot = sdkRoot
        self.bundleResources = bundleResources
        self.catalog = catalog
    }

    /// `Application Support/SDK`, where downloaded SDKs are installed.
    public static func defaultRoot(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SDK", isDirectory: true)
    }

    private func bundledURL(_ sdkName: String) -> URL? {
        let url = bundleResources.appendingPathComponent("SDK/\(sdkName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// One version of an SDK. Names the catalog doesn't list ignore `version`.
    public func status(sdkName: String, version: String) -> Status {
        let bundled = bundledURL(sdkName)
        guard !catalog.pins(sdkName: sdkName).isEmpty else {
            return bundled.map { .installed($0, version: Self.bundledVersion, bytes: 0) } ?? .missing
        }
        guard let pin = catalog.pin(sdkName: sdkName, version: version) else { return .missing }
        let current = sdkRoot.appendingPathComponent("\(sdkName)-\(version)")
        let found = manifest(in: current)
        if let found, found.sdkVersion == version, found.indexSHA256 == pin.indexSHA256 {
            return .installed(current, version: version, bytes: found.installedBytes)
        }
        if let bundled, bundledVersion(of: bundled, sdkName: sdkName) == version {
            return .installed(bundled, version: Self.bundledVersion, bytes: 0)
        }
        return found.map { .outdated(version: $0.sdkVersion) } ?? .missing
    }

    /// The cataloged versions of a device SDK that are installed, newest first.
    public func installedVersions(sdkName: String) -> [String] {
        catalog.pins(sdkName: sdkName).map(\.sdkVersion).filter {
            if case .installed = status(sdkName: sdkName, version: $0) { true } else { false }
        }
    }

    public func sdkPath(sdkName: String, version: String) throws -> String {
        guard case let .installed(url, _, _) = status(sdkName: sdkName, version: version) else { throw SDKLocatorError.notInstalled(sdkName) }
        return url.path
    }

    /// The SDK's own version: the manifest's for a downloaded SDK, else `Version` from the SDK's `SDKSettings.json`
    /// (bundled SDKs). Nil when neither says.
    public func sdkVersion(sdkName: String, version: String) -> String? {
        guard case let .installed(url, installed, _) = status(sdkName: sdkName, version: version) else { return nil }
        return installed == Self.bundledVersion ? Self.sdkVersion(at: url) : installed
    }

    // MARK: Newest installed version (callers that don't choose a version yet)

    /// The newest installed version of a cataloged SDK, else the newest cataloged one (so a failed lookup
    /// still says outdated or missing). Names the catalog doesn't list resolve as `status(sdkName:version:)` does.
    private func defaultVersion(of sdkName: String) -> String {
        installedVersions(sdkName: sdkName).first ?? catalog.newest(sdkName: sdkName)?.sdkVersion ?? ""
    }

    public func status(for sdkName: String) -> Status { status(sdkName: sdkName, version: defaultVersion(of: sdkName)) }

    public func sdkPath(for sdkName: String) throws -> String { try sdkPath(sdkName: sdkName, version: defaultVersion(of: sdkName)) }

    public func sdkVersion(for sdkName: String) -> String? { sdkVersion(sdkName: sdkName, version: defaultVersion(of: sdkName)) }

    /// A bundled SDK's version: what its `SDKSettings.json` says, else the newest cataloged version (older
    /// dev bundles carry no settings).
    private func bundledVersion(of url: URL, sdkName: String) -> String? {
        Self.sdkVersion(at: url) ?? catalog.newest(sdkName: sdkName)?.sdkVersion
    }

    /// `Version` from `<sdk>/SDKSettings.json`; nil when the file is missing or isn't the expected JSON.
    public static func sdkVersion(at sdk: URL) -> String? {
        (try? Data(contentsOf: sdk.appendingPathComponent("SDKSettings.json"))).flatMap(version(inSettings:))
    }

    /// `Version` from the bytes of an `SDKSettings.json`.
    public static func version(inSettings data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["Version"] as? String, !version.isEmpty else { return nil }
        return version
    }

    private func manifest(in dir: URL) -> SDKManifest? {
        let url = dir.appendingPathComponent(StagingArea.manifestName)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SDKManifest.self, from: $0) }
    }
}
