import Foundation

enum ManifestToken: Equatable {
    case identifier(String)
    /// `interpolated` is true when the literal contains `\( … )`; its value is then not a constant.
    case string(String, interpolated: Bool)
    case number(String)
    case punct(String)
    /// `#if`, `#elseif`, `#else`, `#endif` with the rest of the line (the condition).
    case directive(String, condition: String)
}

/// Splits Swift source into the tokens a manifest uses. Comments are dropped.
struct ManifestLexer {
    private let chars: [Character]
    private var i = 0

    init(_ source: String) { chars = Array(source) }

    static func tokens(_ source: String) throws -> [ManifestToken] {
        var lexer = ManifestLexer(source)
        var out: [ManifestToken] = []
        while let token = try lexer.next() { out.append(token) }
        return out
    }

    private func peek(_ offset: Int = 0) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }
    private func has(_ text: String) -> Bool {
        let t = Array(text)
        return i + t.count <= chars.count && Array(chars[i..<i + t.count]) == t
    }

    private mutating func next() throws -> ManifestToken? {
        try skipTrivia()
        guard let c = peek() else { return nil }

        if c == "#" {
            if let raw = try rawString() { return raw }
            return directive()
        }
        if c == "\"" { return try string(hashes: 0) }
        if c == "`" {
            i += 1
            var name = ""
            while let ch = peek(), ch != "`" { name.append(ch); i += 1 }
            i += 1
            return .identifier(name)
        }
        if c.isLetter || c == "_" || c == "$" {
            var name = ""
            while let ch = peek(), ch.isLetter || ch.isNumber || ch == "_" || ch == "$" { name.append(ch); i += 1 }
            return .identifier(name)
        }
        if c.isNumber {
            var text = ""
            while let ch = peek(), ch.isNumber || ch == "_" { text.append(ch); i += 1 }
            return .number(text)
        }
        for op in ["...", "..<", "||", "&&", "==", "!=", ">=", "<=", "+=", "??", "->"] where has(op) {
            i += op.count
            return .punct(op)
        }
        i += 1
        return .punct(String(c))
    }

    private mutating func skipTrivia() throws {
        while let c = peek() {
            if c.isWhitespace { i += 1 }
            else if has("//") { while let ch = peek(), ch != "\n" { i += 1 } }
            else if has("/*") {
                var depth = 0
                repeat {
                    if has("/*") { depth += 1; i += 2 }
                    else if has("*/") { depth -= 1; i += 2 }
                    else if peek() == nil { throw PackageManifestError.unreadable("unterminated comment") }
                    else { i += 1 }
                } while depth > 0
            } else { return }
        }
    }

    private mutating func directive() -> ManifestToken? {
        i += 1
        var name = ""
        while let ch = peek(), ch.isLetter { name.append(ch); i += 1 }
        var condition = ""
        while let ch = peek(), ch != "\n" {
            if has("//") { break }
            condition.append(ch); i += 1
        }
        return .directive(name, condition: condition.trimmingCharacters(in: .whitespaces))
    }

    /// `#"…"#` and `##"…"##`; nil (position unchanged) when the `#` isn't the start of one.
    private mutating func rawString() throws -> ManifestToken? {
        var hashes = 0
        while peek(hashes) == "#" { hashes += 1 }
        guard peek(hashes) == "\"" else { return nil }
        i += hashes
        return try string(hashes: hashes)
    }

    private mutating func string(hashes: Int) throws -> ManifestToken {
        let closing = "\"" + String(repeating: "#", count: hashes)
        let escape = "\\" + String(repeating: "#", count: hashes)
        let multiline = has("\"\"\"")
        i += multiline ? 3 : 1
        var value = ""
        var interpolated = false
        while true {
            guard let c = peek() else { throw PackageManifestError.unreadable("unterminated string") }
            if multiline ? has("\"\"\"" + String(repeating: "#", count: hashes)) : has(closing) {
                i += (multiline ? 3 : 1) + hashes
                break
            }
            if !multiline && c == "\n" { throw PackageManifestError.unreadable("unterminated string") }
            if has(escape) {
                i += escape.count
                guard let e = peek() else { throw PackageManifestError.unreadable("unterminated string") }
                if e == "(" {
                    interpolated = true
                    var depth = 0
                    repeat {
                        if peek() == "(" { depth += 1 } else if peek() == ")" { depth -= 1 } else if peek() == nil {
                            throw PackageManifestError.unreadable("unterminated string")
                        }
                        i += 1
                    } while depth > 0
                    continue
                }
                i += 1
                switch e {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "\"": value.append("\"")
                case "\\": value.append("\\")
                case "0": value.append("\0")
                default: value.append(e)
                }
                continue
            }
            value.append(c); i += 1
        }
        return .string(multiline ? Self.dedent(value) : value, interpolated: interpolated)
    }

    /// Multi-line literals drop the newline after the opening quotes and the indentation of the closing delimiter.
    private static func dedent(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        guard let last = lines.last else { return "" }
        let indent = last.prefix { $0 == " " || $0 == "\t" }.count
        if last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " || $0 == "\t" }.count))) }.joined(separator: "\n")
    }
}
