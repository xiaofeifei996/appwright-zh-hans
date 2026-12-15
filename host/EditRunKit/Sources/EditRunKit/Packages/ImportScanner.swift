import Foundation

/// Reads the modules a Swift source imports, without parsing the rest of the file.
public enum ImportScanner {
    private static let modifiers: Set<String> = ["public", "internal", "package", "private", "fileprivate"]
    private static let kinds: Set<String> = ["typealias", "struct", "class", "enum", "protocol", "var", "func", "let"]

    public static func modules(in sources: [String]) -> Set<String> {
        sources.reduce(into: Set<String>()) { $0.formUnion(modules(in: $1)) }
    }

    /// `import X`, with any attributes or access level before it, `import struct X.Y` and `import X.Sub` all name `X`.
    public static func modules(in source: String) -> Set<String> {
        var found = Set<String>()
        for line in stripComments(source).split(whereSeparator: \.isNewline) {
            for statement in line.split(separator: ";") {
                if let module = module(of: statement) { found.insert(module) }
            }
        }
        return found
    }

    private static func module(of statement: Substring) -> String? {
        var words = statement.split(whereSeparator: { $0 == " " || $0 == "\t" })[...]
        while let first = words.first, first.hasPrefix("@") || modifiers.contains(String(first)) { words = words.dropFirst() }
        guard words.first == "import" else { return nil }
        words = words.dropFirst()
        if let first = words.first, kinds.contains(String(first)) { words = words.dropFirst() }
        guard let path = words.first else { return nil }
        let name = path.split(separator: ".").first.map(String.init) ?? ""
        guard let head = name.unicodeScalars.first, head == "_" || CharacterSet.letters.contains(head),
              name.unicodeScalars.allSatisfy({ $0 == "_" || CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return name
    }

    /// Removes `//` comments and (nested) `/* */` comments, and empties string literals (plain, raw and multi-line), so
    /// neither a comment opener inside a string nor `import` text inside one is misread. Newlines are kept so lines stay lines.
    static func stripComments(_ source: String) -> String {
        let s = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func at(_ k: Int) -> Unicode.Scalar? { k < s.count ? s[k] : nil }
        while i < s.count {
            let c = s[i]
            if c == "/", at(i + 1) == "/" {
                while i < s.count, s[i] != "\n" { i += 1 }
            } else if c == "/", at(i + 1) == "*" {
                i = skipBlockComment(s, from: i, into: &out)
            } else if let end = skipString(s, from: i, into: &out) {
                i = end
            } else {
                out.append(c); i += 1
            }
        }
        return String(out)
    }

    /// Past the (nested) block comment that starts at `start`; its newlines are copied to `out`.
    private static func skipBlockComment(_ s: [Unicode.Scalar], from start: Int, into out: inout String.UnicodeScalarView) -> Int {
        var depth = 0
        var i = start
        while i < s.count {
            if s[i] == "/", i + 1 < s.count, s[i + 1] == "*" { depth += 1; i += 2 }
            else if s[i] == "*", i + 1 < s.count, s[i + 1] == "/" { depth -= 1; i += 2; if depth == 0 { return i } }
            else { if s[i] == "\n" { out.append("\n") }; i += 1 }
        }
        return i
    }

    /// If a string literal starts at `start` (`"`, `"""`, or either behind `#`s), writes `""` and the literal's newlines to
    /// `out` and returns the index after it; nil when none starts there. An unterminated one runs to the end of its line
    /// (or of the file, for a multi-line literal).
    private static func skipString(_ s: [Unicode.Scalar], from start: Int, into out: inout String.UnicodeScalarView) -> Int? {
        var i = start
        var hashes = 0
        while i < s.count, s[i] == "#" { hashes += 1; i += 1 }
        guard i < s.count, s[i] == "\"" else { return nil }
        let isMultiline = i + 2 < s.count && s[i + 1] == "\"" && s[i + 2] == "\""
        i += isMultiline ? 3 : 1
        func closes(at k: Int) -> Int? {
            let quotes = isMultiline ? 3 : 1
            guard k + quotes + hashes <= s.count, (0..<quotes).allSatisfy({ s[k + $0] == "\"" }),
                  (0..<hashes).allSatisfy({ s[k + quotes + $0] == "#" }) else { return nil }
            return k + quotes + hashes
        }
        func isEscape(at k: Int) -> Bool {
            k + hashes < s.count && s[k] == "\\" && (0..<hashes).allSatisfy { s[k + 1 + $0] == "#" }
        }
        out.append(contentsOf: "\"\"".unicodeScalars)
        while i < s.count {
            if let end = closes(at: i) { return end }
            if isEscape(at: i) { i += 1 + hashes + 1; continue }
            if s[i] == "\n" {
                if !isMultiline { return i }
                out.append("\n")
            }
            i += 1
        }
        return i
    }
}
