import Foundation

/// Turns whatever the file picker calls a file into a name that fits `AssetName`.
public enum AttachmentName {
    /// `taken` holds the names already used; a clash, ignoring case, gets `-2`, `-3` and so on before the extension.
    public static func sanitize(_ original: String, taken: Set<String>) -> Result<String, AttachmentReject> {
        let last = original.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let (rawStem, ext) = split(last)
        guard AssetKind.extensions[ext] != nil else { return .failure(.unsupportedType(ext)) }
        let stem = cleaned(rawStem)
        let takenLowercased = Set(taken.map { $0.lowercased() })
        var suffix = 1
        while true {
            let tail = (suffix == 1 ? "" : "-\(suffix)") + "." + ext
            let room = max(1, AssetName.maxLength - tail.count)
            let candidate = String(stem.prefix(room)) + tail
            if !takenLowercased.contains(candidate.lowercased()) { return .success(candidate) }
            suffix += 1
        }
    }

    private static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: ".") else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]).lowercased())
    }

    private static func cleaned(_ stem: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasReplacement = false
        for scalar in stem.unicodeScalars {
            if isSafe(scalar) {
                out.append(scalar); lastWasReplacement = false
            } else if !lastWasReplacement {
                out.append("_"); lastWasReplacement = true
            }
        }
        var result = String(out)
        if let first = result.unicodeScalars.first, first == "." || first == "-" {
            result = "_" + result.dropFirst()
        }
        return result.isEmpty ? "file" : result
    }

    private static func isSafe(_ s: Unicode.Scalar) -> Bool {
        (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
            || s == "_" || s == "." || s == "-"
    }
}
