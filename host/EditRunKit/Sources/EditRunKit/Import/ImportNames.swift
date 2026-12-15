import Foundation

/// Turns arbitrary file names into names a project accepts, and keeps them unique ignoring case.
enum ImportNames {
    static let swiftSuffix = ".swift"

    /// A name `ProjectStore.validateFileName` accepts, as close to `raw` (a `.swift` file name) as possible.
    static func sourceName(_ raw: String) -> String {
        var stem = String(raw.dropLast(raw.hasSuffix(swiftSuffix) ? swiftSuffix.count : 0))
        stem = String(stem.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == "/" ? "_" : Character($0) })
        while stem.contains("..") { stem = stem.replacingOccurrences(of: "..", with: "_") }
        stem = String(stem.drop { $0 == "." })
        let name = (stem.isEmpty ? "File" : stem) + swiftSuffix
        return (try? ProjectStore.validateFileName(name, existing: [])) != nil ? name : "File" + swiftSuffix
    }

    /// A plain asset name (`AssetName.isPlainName`) keeping `raw`'s extension; nil when the extension isn't an asset
    /// type (which also bounds its length).
    static func assetName(_ raw: String) -> String? {
        let ext = AssetName.fileExtension(of: raw)
        guard AssetKind(fileName: raw) != nil, ext.count + 2 <= AssetName.maxLength else { return nil }
        var stem = String(raw.dropLast(ext.count + 1))
        stem = String(stem.unicodeScalars.map { isPlain($0) ? Character($0) : "_" })
        if let first = stem.unicodeScalars.first, !(isAlnum(first) || first == "_") { stem = "_" + stem }
        if stem.isEmpty { stem = "asset" }
        let suffix = "." + ext
        return String(stem.prefix(max(1, AssetName.maxLength - suffix.count))) + suffix
    }

    /// A folder name made safe to use as a prefix: letters, digits and underscores.
    static func prefix(_ folder: String) -> String {
        String(folder.unicodeScalars.map { isAlnum($0) || $0 == "_" ? Character($0) : "_" })
    }

    /// The key two names collide on: Unicode case folding over the composed form, as APFS compares names
    /// (`σ.swift` and `ς.swift` are one file there). Every import collision check uses it.
    static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    /// The first of `candidates` whose `collisionKey` is not in `taken`, else the last candidate with `_2`, `_3`, …
    /// before its extension. `maxLength` caps the result for asset names.
    static func unique(_ candidates: [String], taken: Set<String>, maxLength: Int = .max) -> String {
        if let free = candidates.first(where: { $0.count <= maxLength && !taken.contains(collisionKey($0)) }) { return free }
        let base = candidates[candidates.count - 1]
        let ext = base.lastIndex(of: ".").map { String(base[$0...]) } ?? ""
        let stem = String(base.dropLast(ext.count))
        var n = 2
        while true {
            let tail = "_\(n)" + ext
            let name = String(stem.prefix(max(1, maxLength - tail.count))) + tail
            if !taken.contains(collisionKey(name)) { return name }
            n += 1
        }
    }

    static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func isAlnum(_ s: Unicode.Scalar) -> Bool {
        (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func isPlain(_ s: Unicode.Scalar) -> Bool { isAlnum(s) || s == "_" || s == "." || s == "-" }
}
