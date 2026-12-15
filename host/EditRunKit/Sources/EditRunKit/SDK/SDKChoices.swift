import Foundation

/// What the UI lists about iOS SDK versions: the project picker's options and the delete warning.
public enum SDKChoices {
    public struct Option: Equatable, Sendable, Identifiable {
        public let version: String
        public let isInstalled: Bool
        /// False for a version this Appwright can't download (a project imported from a newer one).
        public let isCataloged: Bool
        public var id: String { version }
    }

    /// Every catalog version, newest first, plus the project's own version when the catalog lacks it.
    public static func options(projectVersion: String, installed: [String], catalog: SDKCatalog.Catalog,
                               sdkName: String = "iphoneos") -> [Option] {
        let cataloged = catalog.pins(sdkName: sdkName).map(\.sdkVersion)
        var versions = cataloged
        if !versions.contains(projectVersion) { versions.insert(projectVersion, at: 0) }
        return versions.map { Option(version: $0, isInstalled: installed.contains($0), isCataloged: cataloged.contains($0)) }
    }

    /// "Used by 3 projects: A, B, C"; nil when nothing uses the SDK.
    public static func usedByText(_ projects: [String]) -> String? {
        guard !projects.isEmpty else { return nil }
        return "Used by \(projects.count) project\(projects.count == 1 ? "" : "s"): \(projects.joined(separator: ", "))"
    }
}
