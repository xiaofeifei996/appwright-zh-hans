import Foundation

/// The newest tools version the bundled compiler can honour.
public enum ManifestLimits {
    public static let maxToolsVersion = SemanticVersion(6, 4, 0)
}

public enum PackageManifestError: Error, Equatable, Sendable {
    case unreadable(String)
    case needsNewerSwift(tools: String)

    public var message: String {
        switch self {
        case .unreadable(let detail): "Can't read this package's Package.swift (\(detail))."
        case .needsNewerSwift(let tools):
            "This package needs a newer Swift (tools version \(tools); this app supports up to \(ManifestLimits.maxToolsVersion.major).\(ManifestLimits.maxToolsVersion.minor))."
        }
    }
}

/// What a `Package.swift` declares, read statically. Platform and configuration conditions are already evaluated
/// for iOS debug, so a dependency or setting that doesn't apply is not in the model.
public struct PackageManifest: Equatable, Sendable {
    public struct Product: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case library, executable, plugin }
        public let name: String
        public let kind: Kind
        public let targets: [String]
    }

    public struct Dependency: Equatable, Sendable {
        public enum Requirement: Equatable, Sendable {
            case versions(VersionRequirement)
            /// A branch, revision, local path or registry id: never buildable. The text says why.
            case unsupported(String)
        }
        public let url: String
        public let requirement: Requirement
    }

    public enum TargetDependency: Equatable, Sendable {
        case target(String)
        case product(name: String, package: String)
        /// A bare string: a target of this package, else a product of a dependency with that name.
        case byName(String)
    }

    public struct Settings: Equatable, Sendable {
        /// Frontend arguments, one array per flag, e.g. `["-DFOO"]` or `["-enable-upcoming-feature", "ExistentialAny"]`.
        public var flags: [[String]] = []
        public var languageMode: Int?
        /// Reasons the target can't be built (`unsafeFlags`, C++ interoperability).
        public var unsupported: [String] = []
        public init() {}
    }

    /// A `resources:` rule of a target. SwiftPM's other rules (`.embedInCode`, a localized `.process`) are recorded as
    /// unsupported on the target's settings instead.
    public enum ResourceRule: Equatable, Sendable {
        /// Files flattened into the target's resource bundle (`.lproj` folders and catalogs are processed).
        case process(String)
        /// A directory or file copied as it is.
        case copy(String)

        public var path: String {
            switch self { case .process(let path), .copy(let path): path }
        }
    }

    public struct Target: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case regular, executable, test, binary, macro, plugin, systemLibrary }
        public let name: String
        public let kind: Kind
        public let dependencies: [TargetDependency]
        public let path: String?
        public let exclude: [String]
        public let sources: [String]?
        public let resources: [ResourceRule]
        public var hasResources: Bool { !resources.isEmpty }
        public let publicHeadersPath: String?
        public let hasCSettings: Bool
        public let usesPlugins: Bool
        public var settings: Settings

        public var moduleName: String { PackageManifest.moduleName(for: name) }
    }

    public let name: String
    public let toolsVersion: SemanticVersion
    /// The package's `defaultLocalization` (`"en"` or `.init("en")`), when it sets one.
    public let defaultLocalization: String?
    public let products: [Product]
    public let dependencies: [Dependency]
    public let targets: [Target]
    /// The highest of the package's `swiftLanguageModes` (or `swiftLanguageVersions`), when it lists any.
    public let languageMode: Int?

    public func target(named name: String) -> Target? { targets.first { $0.name == name } }

    /// The dependency that provides `need`: the one `.product(name:package:)` names, else (for a bare product name)
    /// the only dependency. Matched the way SwiftPM names a dependency: last URL component, lowercased, without `.git`.
    public func dependency(for need: ExternalDependency) -> Dependency? {
        let wanted = (need.package ?? need.product).lowercased()
        if let found = dependencies.first(where: { Self.packageName(of: $0.url) == wanted }) { return found }
        return need.package == nil && dependencies.count == 1 ? dependencies[0] : nil
    }

    /// The name SwiftPM calls a dependency by: the last path component of its URL, without `.git`, lowercased.
    public static func packageName(of url: String) -> String {
        var name = url.split(separator: "/").last.map(String.init) ?? url
        if name.lowercased().hasSuffix(".git") { name.removeLast(4) }
        return name.lowercased()
    }

    /// The Swift language mode to compile `target` in: its own setting, else the package's, else by tools version.
    public func languageMode(for target: Target) -> Int {
        target.settings.languageMode ?? languageMode ?? (toolsVersion.major >= 6 ? 6 : 5)
    }

    /// The C99 identifier SwiftPM derives a module name from: non-alphanumerics become `_`, and a leading digit gets one.
    public static func moduleName(for targetName: String) -> String {
        var out = String(targetName.map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_" ? $0 : "_" })
        if let first = out.first, first.isNumber { out = "_" + out }
        return out
    }

    /// Largest Package.swift read; real manifests are a few KB.
    public static let maxSourceBytes = 1 << 20

    public static func parse(_ source: String) throws -> PackageManifest {
        guard source.utf8.count <= maxSourceBytes else { throw PackageManifestError.unreadable("it is larger than 1 MB") }
        return try ManifestInterpreter(source: source).manifest()
    }
}

/// Chooses which manifest file SwiftPM would read: the highest `Package@swift-X[.Y].swift` not above the compiler,
/// else `Package.swift`.
public enum ManifestSelector {
    public static func select(from fileNames: [String]) -> String? {
        var best: (version: SemanticVersion, name: String)?
        for name in fileNames {
            guard name.hasPrefix("Package@swift-"), name.hasSuffix(".swift") else { continue }
            let text = name.dropFirst("Package@swift-".count).dropLast(".swift".count)
            let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...3).contains(parts.count), !parts.contains(nil) else { continue }
            let numbers = parts.compactMap { $0 } + [0, 0]
            let version = SemanticVersion(numbers[0], numbers[1], parts.count == 3 ? numbers[2] : 0)
            guard version <= ManifestLimits.maxToolsVersion else { continue }
            if best == nil || version > best!.version { best = (version, name) }
        }
        return best?.name ?? (fileNames.contains("Package.swift") ? "Package.swift" : nil)
    }
}
