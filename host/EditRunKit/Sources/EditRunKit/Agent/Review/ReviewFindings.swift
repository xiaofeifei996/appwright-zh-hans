import Foundation

/// One problem a review found.
public struct ReviewFinding: Codable, Equatable, Sendable {
    public enum Severity: String, Codable, CaseIterable, Comparable, Sendable {
        case high, medium, low
        public static func < (a: Severity, b: Severity) -> Bool { a.rank < b.rank }
        private var rank: Int { switch self { case .high: 0; case .medium: 1; case .low: 2 } }
    }
    public var severity: Severity
    public var file: String
    /// The line in `file`; nil when the reviewer couldn't point at one.
    public var line: Int?
    public var problem: String
    public var fix: String

    public init(severity: Severity, file: String, line: Int?, problem: String, fix: String) {
        self.severity = severity; self.file = file; self.line = line; self.problem = problem; self.fix = fix
    }
}

/// The reviewer's final tool: how it hands back its findings. The API can't be forced to call a tool while thinking is
/// on, so the reviewer is asked to, and nudged once if it doesn't.
public enum ReviewFindings {
    public static let toolName = "report_findings"
    public static let maxFindings = 8

    static let spec = ToolSpec(
        name: toolName,
        description: "Report the result of your review. Call it exactly once, when you are done. Pass an empty findings array when you found no real problems. At most \(maxFindings) findings, most serious first.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["findings": .object([
                "type": .string("array"),
                "description": .string("The problems found; empty when the code is fine."),
                "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "severity": .object(["type": .string("string"), "enum": .array(ReviewFinding.Severity.allCases.map { .string($0.rawValue) }),
                                             "description": .string("high: crashes, data loss or a feature that doesn't work. medium: wrong behavior in some cases, broken layout, inaccessible. low: minor.")]),
                        "file": .object(["type": .string("string"), "description": .string("The file name, such as ContentView.swift.")]),
                        "line": .object(["type": .string("integer"), "description": .string("The line number in that file, or 0 when unknown.")]),
                        "problem": .object(["type": .string("string"), "description": .string("One sentence: what goes wrong and when.")]),
                        "fix": .object(["type": .string("string"), "description": .string("One sentence: how to fix it.")]),
                    ]),
                    "required": .array(["severity", "file", "line", "problem", "fix"].map { .string($0) }),
                    "additionalProperties": .bool(false),
                ]),
            ])]),
            "required": .array([.string("findings")]),
            "additionalProperties": .bool(false),
        ]))

    /// Reads the tool's input. Findings beyond the cap are dropped, least serious first. The message of a failure is
    /// written for the model, which gets one chance to fix it.
    public static func parse(_ input: JSONValue?) -> Result<[ReviewFinding], ToolInputError> {
        guard let input, case .array(let items)? = input["findings"] else {
            return .failure(ToolInputError("report_findings needs a \"findings\" array (empty when there are no problems)."))
        }
        var findings: [ReviewFinding] = []
        for (index, item) in items.enumerated() {
            switch finding(from: item, position: index + 1) {
            case .success(let found): findings.append(found)
            case .failure(let error): return .failure(error)
            }
        }
        // `sorted` isn't stable, so order by severity and original position.
        let ordered = findings.enumerated().sorted { ($0.element.severity, $0.offset) < ($1.element.severity, $1.offset) }.map(\.element)
        return .success(Array(ordered.prefix(maxFindings)))
    }

    private static func finding(from item: JSONValue, position: Int) -> Result<ReviewFinding, ToolInputError> {
        guard let raw = item["severity"]?.stringValue, let severity = ReviewFinding.Severity(rawValue: raw) else {
            return .failure(ToolInputError("Finding \(position): severity must be one of high, medium, low."))
        }
        var text: [String: String] = [:]
        for key in ["file", "problem", "fix"] {
            guard let value = item[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return .failure(ToolInputError("Finding \(position): \"\(key)\" is missing or empty."))
            }
            text[key] = value
        }
        guard let line = item["line"]?.intValue, line >= 0 else {
            return .failure(ToolInputError("Finding \(position): \"line\" must be a whole number, 0 when unknown."))
        }
        return .success(ReviewFinding(severity: severity, file: text["file"]!, line: line == 0 ? nil : line,
                                      problem: text["problem"]!, fix: text["fix"]!))
    }
}
