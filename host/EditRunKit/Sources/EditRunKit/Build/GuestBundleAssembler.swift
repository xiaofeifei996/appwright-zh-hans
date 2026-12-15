import Foundation

/// What went into a guest bundle beside its code, for `result.json`.
public struct PackagedAssets: Codable, Equatable, Sendable {
    public let names: [String]
    public let totalBytes: Int
    public init(names: [String], totalBytes: Int) { self.names = names; self.totalBytes = totalBytes }
}

/// Lays out a guest `.app`: the executable, `Info.plist` and the project's assets at their relative paths, where
/// `Bundle.main.url(forResource:withExtension:subdirectory:)` finds them. Pure `FileManager` work, so it is testable here.
public enum GuestBundleAssembler {
    public enum Failure: Error, Equatable, LocalizedError {
        case assetClashesWithBundle(String)
        case invalidAssetPath(String)
        /// A string catalog that doesn't compile; the error names the file.
        case catalog(CatalogError)
        /// A catalog's compiled output would overwrite a hand-written file at the same path.
        case compiledOutputClash(catalog: String, output: String, existing: String)
        /// A package resource file whose path isn't safe to write into a bundle.
        case invalidResourcePath(bundle: String, path: String)
        /// A package resource that isn't a plain file on disk.
        case unreadableResource(bundle: String, path: String)
        case duplicateResourceBundle(String)
        /// Two of a package bundle's final files (copied, processed or compiled) land on one path, or one is a file where the other needs a folder.
        case resourceClash(bundle: String, first: String, second: String)
        /// A package's resources that don't compile (a bad string catalog). The package is at fault, so the agent can't fix it.
        case packageResources(bundle: String, reason: String)
        public var errorDescription: String? {
            switch self {
            case .catalog(let error): error.errorDescription
            case .compiledOutputClash(let catalog, let output, let existing):
                "\(catalog) compiles to \(output), which clashes with \(existing). Delete one of them."
            case .invalidResourcePath(let bundle, let path): "\(bundle) has a resource path that can't go in an app bundle: \(path)."
            case .unreadableResource(let bundle, let path): "\(bundle) has a resource that isn't a plain file: \(path)."
            case .packageResources(let bundle, let reason): "\(bundle) has resources that can't be packaged: \(reason)"
            case .resourceClash(let bundle, let first, let second): "\(bundle) would have both \(first) and \(second) at one path."
            case .duplicateResourceBundle(let name): "Two packages would both produce \(name)."
            case .assetClashesWithBundle(let name): "The asset \(name) would overwrite a file the app bundle needs."
            case .invalidAssetPath(let path): "The asset path \"\(path)\" is not valid inside an app bundle."
            }
        }
    }

    /// Replaces any bundle already at `app`. Assets are cloned (`copyItem` clones on APFS), never moved, to the same
    /// relative path under `app`; string catalogs are compiled to `.lproj` tables instead (see `GuestBundleLocalization`).
    /// Each of `resourceBundles` goes to `app/<Package>_<Target>.bundle`, with an identifier under the app's own.
    /// The plist is serialized last, once the languages in the bundle are known: it gains `CFBundleDevelopmentRegion`
    /// (unless the caller set one) and, when any `.lproj` exists, `CFBundleLocalizations`.
    @discardableResult
    public static func assemble(executable: URL, executableName: String, infoPlist: [String: Any],
                                assets: [(path: String, url: URL)], resourceBundles: [ResourceBundleSpec] = [],
                                into app: URL) throws -> PackagedAssets {
        let fm = FileManager.default
        // Defence in depth: the store and `AssetPath` already refuse these, but this is what writes into the `.app`.
        for asset in assets {
            let parts = asset.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard (1...AssetPath.maxDepth).contains(parts.count), parts.allSatisfy(AssetName.isPlainName) else {
                throw Failure.invalidAssetPath(asset.path)
            }
            if AssetPath.isReservedTopLevel(parts[0], executableName: executableName) { throw Failure.assetClashesWithBundle(asset.path) }
        }
        let localization = try GuestBundleLocalization.compile(assets: assets)
        let appBundleID = (infoPlist["CFBundleIdentifier"] as? String) ?? ""
        try? fm.removeItem(at: app)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let exe = app.appendingPathComponent(executableName)
        try fm.copyItem(at: executable, to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        var total = 0
        for asset in assets {
            total += (try fm.attributesOfItem(atPath: asset.url.path)[.size] as? Int) ?? 0
        }
        for asset in localization.copied {
            let target = app.appendingPathComponent(asset.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: asset.url, to: target)
        }
        for output in localization.outputs {
            let target = app.appendingPathComponent(output.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try output.data.write(to: target)
        }
        try GuestBundleResources.lay(resourceBundles, into: app, appBundleID: appBundleID, executableName: executableName)
        var info = infoPlist
        if info["CFBundleDevelopmentRegion"] == nil { info["CFBundleDevelopmentRegion"] = localization.developmentRegion }
        let languages = GuestBundleLocalization.languages(in: app)
        if !languages.isEmpty { info["CFBundleLocalizations"] = languages }
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Info.plist"))
        return PackagedAssets(names: assets.map(\.path).sorted(), totalBytes: total)
    }
}
