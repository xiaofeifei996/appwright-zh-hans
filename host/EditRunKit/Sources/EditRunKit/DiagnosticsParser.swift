import Foundation

public struct Diagnostic: Equatable, Sendable, Codable {
    public enum Severity: String, Sendable, Codable { case error, warning }

    public let file: String?
    public let line: Int
    public let column: Int
    public let severity: Severity
    public let message: String
    public var notes: [String]

    public init(file: String?, line: Int, column: Int, severity: Severity, message: String, notes: [String] = []) {
        self.file = file
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
        self.notes = notes
    }
}

/// Parses `-diagnostic-style llvm` frontend output (`file:line:col: severity: message`).
public enum DiagnosticsParser {
    private static let located = try! NSRegularExpression(
        pattern: #"^(.+?):(\d+):(\d+): (error|warning|note): (.*)$"#)
    private static let unknown = try! NSRegularExpression(
        pattern: #"^<unknown>:0: (error|warning|note): (.*)$"#)

    public static func parse(log: String, snapshotDir: String) -> [Diagnostic] {
        let snapshotPrefix = snapshotDir.hasSuffix("/") ? snapshotDir : snapshotDir + "/"
        var result: [Diagnostic] = []
        var seen = Set<String>()

        func append(_ d: Diagnostic) {
            let key = "\(d.file ?? "")|\(d.line)|\(d.column)|\(d.severity.rawValue)|\(d.message)"
            if seen.insert(key).inserted { result.append(d) }
        }
        func attach(note: String) {
            guard var last = result.popLast() else { return }
            last.notes.append(note)
            result.append(last)
        }

        for raw in log.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let range = NSRange(line.startIndex..., in: line)
            if let m = located.firstMatch(in: line, range: range) {
                let path = capture(m, 1, in: line)
                let row = Int(capture(m, 2, in: line)) ?? 0
                let col = Int(capture(m, 3, in: line)) ?? 0
                let kind = capture(m, 4, in: line)
                let text = capture(m, 5, in: line)
                if kind == "note" { attach(note: text); continue }
                let severity = Diagnostic.Severity(rawValue: kind)!
                if path.hasPrefix(snapshotPrefix) {
                    append(Diagnostic(file: String(path.dropFirst(snapshotPrefix.count)), line: row, column: col,
                                      severity: severity, message: text))
                } else {
                    append(Diagnostic(file: nil, line: row, column: col, severity: severity, message: "\(path): \(text)"))
                }
            } else if let m = unknown.firstMatch(in: line, range: range) {
                let kind = capture(m, 1, in: line)
                let text = capture(m, 2, in: line)
                if kind == "note" { attach(note: text); continue }
                append(Diagnostic(file: nil, line: 0, column: 0, severity: Diagnostic.Severity(rawValue: kind)!, message: text))
            }
        }
        return result
    }

    private static func capture(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String {
        Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
    }
}
