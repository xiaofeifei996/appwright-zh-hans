import Foundation

/// What an import did besides copying files one to one: renames, skips and warnings. A clean report is not shown.
public struct ImportReport: Equatable, Sendable {
    public struct Rename: Equatable, Sendable {
        /// The tree path.
        public let from: String
        /// The project name it got.
        public let to: String
        public init(from: String, to: String) { self.from = from; self.to = to }
    }

    public enum SkipReason: Equatable, Sendable {
        case tooLarge(limit: Int)
        case overQuota(limit: Int)
        case wrongContents(expected: String)
        case invalidName
        case invalidContents
        case unreadable

        public var text: String {
            switch self {
            case .tooLarge(let limit): "larger than \(AssetSize.label(limit))"
            case .overQuota(let limit): "the project's assets would pass \(AssetSize.label(limit))"
            case .wrongContents(let expected): "isn't \(expected)"
            case .invalidName: "its name can't be used in a project"
            case .invalidContents: "its contents aren't valid"
            case .unreadable: "couldn't be read"
            }
        }
    }

    public struct Skip: Equatable, Sendable {
        public let path: String
        public let reason: SkipReason
        public init(path: String, reason: SkipReason) { self.path = path; self.reason = reason }
    }

    /// Files a project can't hold, counted rather than listed.
    public enum SkipKind: String, CaseIterable, Comparable, Sendable {
        case assetCatalog, interfaceBuilder, infoPlist, entitlements, nativeCode, repoDocs, other

        public var label: String {
            switch self {
            case .assetCatalog: "asset catalogs (.xcassets)"
            case .interfaceBuilder: "storyboards and XIBs"
            case .infoPlist: "Info.plist files"
            case .entitlements: "entitlements files"
            case .nativeCode: "Objective-C, C and C++ files"
            case .repoDocs: "repo docs (README, LICENSE…)"
            case .other: "other files"
            }
        }

        public static func < (a: SkipKind, b: SkipKind) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }

    public enum Warning: Equatable, Sendable {
        case noEntryPoint
        case multipleEntryPoints([String])
        /// Files outside `Resources/` and `Assets/` that went to the top of `Assets/`.
        case assetsOutsideResources(Int)
        case invalidDomainsDropped([String])
        case invalidFlagsDropped([String])
        /// The archive's SDK version isn't a plain version number, so the default was used.
        case invalidSDKVersionReplaced(String, with: String)
        case packageNotOnGitHub(String)
        case packageWithoutVersion(String)
        case packageManifestUnreadable(String)
        case packageFailed(url: String, reason: String)
        case bundleIDReplaced
        /// A `project.json` field that couldn't be read, so its default was used.
        case manifestFieldIgnored(String)

        public var text: String {
            switch self {
            case .noEntryPoint: "No app entry point: no file has @main and there is no main.swift."
            case .multipleEntryPoints(let files): "More than one entry point: \(files.joined(separator: ", "))."
            case .assetsOutsideResources(let n): "\(n) file\(n == 1 ? "" : "s") outside Resources/ and Assets/ went to the top of Assets/."
            case .invalidDomainsDropped(let d): "Dropped approved domains that aren't valid: \(d.joined(separator: ", "))."
            case .invalidFlagsDropped(let f): "Dropped custom flags that aren't valid: \(f.joined(separator: ", "))."
            case let .invalidSDKVersionReplaced(_, replacement): "The archive's iOS SDK version couldn't be read, so the project uses iOS \(replacement)."
            case .packageNotOnGitHub(let url): "Package \(url) isn't on GitHub, so it wasn't added."
            case .packageWithoutVersion(let url): "Package \(url) is pinned to a branch or revision, so it wasn't added."
            case .packageManifestUnreadable(let why): "Package.swift couldn't be read (\(why)), so no packages were added from it."
            case .packageFailed(let url, let reason): "Package \(url) couldn't be added: \(reason)"
            case .bundleIDReplaced: "The archive's bundle ID couldn't be used, so the project got a new one."
            case .manifestFieldIgnored(let field): "project.json's “\(field)” couldn't be read, so the default was used."
            }
        }
    }

    public var sourceCount = 0
    public var assetCount = 0
    public var packageCount = 0
    public var renames: [Rename] = []
    public var skips: [Skip] = []
    public var skippedByKind: [SkipKind: Int] = [:]
    public var warnings: [Warning] = []

    public init() {}

    public var isClean: Bool { renames.isEmpty && skips.isEmpty && skippedByKind.isEmpty && warnings.isEmpty }
}
