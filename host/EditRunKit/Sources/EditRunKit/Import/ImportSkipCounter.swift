import Foundation

/// Counts files a project can't hold by kind. An asset catalog counts once, however many files it has.
struct ImportSkipCounter {
    private(set) var counts: [ImportReport.SkipKind: Int] = [:]
    private var catalogs = Set<String>()

    mutating func add(_ path: String) {
        let components = path.split(separator: "/").map(String.init)
        if let index = components.firstIndex(where: { $0.lowercased().hasSuffix(".xcassets") }) {
            let catalog = components[...index].joined(separator: "/")
            if catalogs.insert(catalog).inserted { counts[.assetCatalog, default: 0] += 1 }
            return
        }
        counts[Self.kind(of: components.last ?? path), default: 0] += 1
    }

    /// Counts `path` under a kind the caller already decided.
    mutating func add(_ path: String, as kind: ImportReport.SkipKind) {
        counts[kind, default: 0] += 1
    }

    static func kind(of fileName: String) -> ImportReport.SkipKind {
        let lower = fileName.lowercased()
        switch AssetName.fileExtension(of: lower) {
        case "storyboard", "xib": return .interfaceBuilder
        case "entitlements": return .entitlements
        case "m", "mm", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx": return .nativeCode
        case "plist" where lower == "info.plist" || lower.hasSuffix("-info.plist"): return .infoPlist
        default: return .other
        }
    }
}
