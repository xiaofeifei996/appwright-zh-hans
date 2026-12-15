import Foundation

public enum BuildFeedback {
    public static let maxDiagnostics = 30
    /// The most a failed build's result may take. Past it, the remaining diagnostics fall back to one line each.
    public static let maxBytes = 8192

    /// `file:line:col: error: message` lines, errors first, capped, with a trailing "… and N more".
    public static func format(_ diagnostics: [Diagnostic]) -> String {
        let ordered = ordered(diagnostics)
        var lines = ordered.prefix(maxDiagnostics).map(headline)
        if let more = moreLine(ordered) { lines.append(more) }
        return lines.joined(separator: "\n")
    }

    /// A failed build's result for the agent: "Build failed with N errors:", then each shown diagnostic. With `source`
    /// (a project file's text by name), each one also gets the failing line with its neighbours, a caret under the
    /// column and its notes, as long as the whole result stays within `maxBytes`. Without it, one line each.
    public static func failure(_ diagnostics: [Diagnostic], source: ((String) -> String?)?) -> String {
        let header = headerLine(diagnostics)
        guard let source else { return header + "\n" + format(diagnostics) }
        let ordered = ordered(diagnostics)
        let shown = Array(ordered.prefix(maxDiagnostics))
        let more = moreLine(ordered)
        var files: [String: [Substring]?] = [:]
        func lines(of file: String) -> [Substring]? {
            if let cached = files[file] { return cached }
            let split = source(file).map(Self.lines)
            files[file] = split
            return split
        }
        // Bytes the one-line forms of the diagnostics after index i (and the "more" line) need, so a full block is
        // only used when everything after it still fits on one line each.
        let oneLineCosts = shown.map { headline($0).utf8.count + 1 }
        var restCost = oneLineCosts.reduce(0, +) + (more.map { $0.utf8.count + 1 } ?? 0)
        var parts = [header]
        var used = header.utf8.count
        for (index, diagnostic) in shown.enumerated() {
            restCost -= oneLineCosts[index]
            let block = Self.block(diagnostic, lines: diagnostic.file.flatMap(lines(of:)))
            let full = used + block.utf8.count + 1 + restCost <= maxBytes
            let chosen = full ? block : headline(diagnostic)
            parts.append(chosen)
            used += chosen.utf8.count + 1
        }
        if let more { parts.append(more) }
        return parts.joined(separator: "\n")
    }

    // MARK: Pieces

    private static func ordered(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.filter { $0.severity == .error } + diagnostics.filter { $0.severity != .error }
    }

    private static func headerLine(_ diagnostics: [Diagnostic]) -> String {
        let errors = diagnostics.filter { $0.severity == .error }.count
        return errors == 0 ? "Build failed:" : "Build failed with \(errors) error\(errors == 1 ? "" : "s"):"
    }

    private static func headline(_ d: Diagnostic) -> String {
        "\(d.file ?? "<unknown>"):\(d.line):\(d.column): \(d.severity.rawValue): \(d.message)"
    }

    private static func moreLine(_ ordered: [Diagnostic]) -> String? {
        ordered.count > maxDiagnostics ? "… and \(ordered.count - maxDiagnostics) more" : nil
    }

    /// The headline, the source excerpt when the file's lines are known and the line is in range, then the notes.
    private static func block(_ d: Diagnostic, lines: [Substring]?) -> String {
        let excerpt = lines.flatMap { excerpt(of: d, in: $0) } ?? []
        return ([headline(d)] + excerpt + d.notes.map { "    note: \($0)" }).joined(separator: "\n")
    }

    /// The line before, the failing line with a caret line under it, and the line after, numbered as in the file.
    private static func excerpt(of d: Diagnostic, in lines: [Substring]) -> [String]? {
        guard lines.indices.contains(d.line - 1) else { return nil }
        let numbers = max(1, d.line - 1)...min(lines.count, d.line + 1)
        let width = String(numbers.upperBound).count
        let gutter = { (label: String) in "  " + String(repeating: " ", count: width - label.count) + label + " | " }
        return numbers.flatMap { number -> [String] in
            let line = lines[number - 1]
            let row = gutter(String(number)) + line
            guard number == d.line else { return [row] }
            return [row, gutter("") + caretPadding(line, column: d.column) + "^"]
        }
    }

    /// Whitespace as wide as the line up to `column` (a 1-based UTF-8 offset, as swiftc reports it): tabs are kept
    /// so the caret lines up, and a column past the line's end stops at the end.
    private static func caretPadding(_ line: Substring, column: Int) -> String {
        var budget = max(column - 1, 0)
        var padding = ""
        // A column inside a multi-byte character points at that character.
        for character in line {
            let bytes = character.utf8.count
            guard bytes <= budget else { break }
            budget -= bytes
            padding.append(character == "\t" ? "\t" : " ")
        }
        return padding
    }

    /// A file's lines without their line ends; a final line end doesn't start another line.
    private static func lines(_ text: String) -> [Substring] {
        // "\r\n" is one Character, so it is matched as itself.
        var lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}
