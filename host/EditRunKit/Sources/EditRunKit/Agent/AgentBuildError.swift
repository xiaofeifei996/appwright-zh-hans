import Foundation

/// One compile error kept in the thread log so a failed build row can show what went wrong.
public struct AgentBuildError: Codable, Equatable, Sendable {
    /// The file's display name; nil for an error with no source location (a link failure).
    public let file: String?
    public let line: Int
    public let column: Int
    public let message: String

    public init(file: String?, line: Int, column: Int, message: String) {
        self.file = file; self.line = line; self.column = column; self.message = message
    }

    /// The first `limit` errors of a failed build, in source order; warnings are dropped.
    public static func first(_ diagnostics: [Diagnostic], limit: Int = 3) -> [AgentBuildError] {
        diagnostics.lazy
            .filter { $0.severity == .error }
            .prefix(limit)
            .map { AgentBuildError(file: $0.file.map { ($0 as NSString).lastPathComponent }, line: $0.line,
                                   column: $0.column, message: $0.message) }
    }
}
