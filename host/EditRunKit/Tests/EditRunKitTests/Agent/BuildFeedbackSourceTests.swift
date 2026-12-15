import Testing
import Foundation
@testable import EditRunKit

private func diag(_ line: Int, _ column: Int, _ message: String, file: String = "A.swift",
                  severity: Diagnostic.Severity = .error, notes: [String] = []) -> Diagnostic {
    Diagnostic(file: file, line: line, column: column, severity: severity, message: message, notes: notes)
}

private let source = "import SwiftUI\nstruct A: View {\n    var body: some View { Text(x) }\n}\n"
private func reader(_ files: [String: String]) -> (String) -> String? { { files[$0] } }

@Suite struct BuildFeedbackSourceTests {
    @Test func anErrorShowsItsLineWithNeighboursNumberedAsInTheFile() {
        let text = BuildFeedback.failure([diag(3, 32, "cannot find 'x' in scope")], source: reader(["A.swift": source]))
        #expect(text == """
        Build failed with 1 error:
        A.swift:3:32: error: cannot find 'x' in scope
          2 | struct A: View {
          3 |     var body: some View { Text(x) }
            |                                ^
          4 | }
        """)
    }

    @Test func theFirstAndLastLinesHaveOnlyTheNeighbourThatExists() {
        let first = BuildFeedback.failure([diag(1, 1, "e")], source: reader(["A.swift": source]))
        #expect(first.contains("  1 | import SwiftUI\n    | ^\n  2 | struct A: View {"))
        #expect(!first.contains("  0 |"))
        let last = BuildFeedback.failure([diag(4, 1, "e")], source: reader(["A.swift": "a\nb\nc\nd"]))
        #expect(last.hasSuffix("  3 | c\n  4 | d\n    | ^"))
    }

    @Test func theCaretKeepsTabsAndNeverPassesTheLineEnd() throws {
        let tabbed = BuildFeedback.failure([diag(1, 3, "e")], source: reader(["A.swift": "\tx y\n"]))
        #expect(tabbed.contains("  1 | \tx y\n    | \t ^"))
        // Columns are UTF-8 offsets: "é" is two bytes, so column 5 is the "x" after it, and a column past the end
        // clamps to the end of the line.
        let accented = BuildFeedback.failure([diag(1, 5, "e")], source: reader(["A.swift": "\"é\"x\n"]))
        #expect(accented.contains("  1 | \"é\"x\n    |    ^"))
        let past = BuildFeedback.failure([diag(1, 99, "e")], source: reader(["A.swift": "ab\n"]))
        let caret = try #require(past.split(separator: "\n").last)
        #expect(caret == "    |   ^")
    }

    @Test func notesFollowTheirErrorIndented() {
        let text = BuildFeedback.failure([diag(2, 1, "e", notes: ["did you mean 'y'?"])], source: reader(["A.swift": source]))
        #expect(text.hasSuffix("    | ^\n  3 |     var body: some View { Text(x) }\n    note: did you mean 'y'?"))
    }

    @Test func pastTheByteCapTheRestFallBackToOneLineEachAndAllAreNamed() {
        // About 550 bytes a block, so 30 blocks would be twice the cap.
        let long = String(repeating: "let value = 1 // " + String(repeating: "x", count: 150) + "\n", count: 400)
        let diagnostics = (1...30).map { diag($0 * 10, 5, "problem \($0)") }
        let text = BuildFeedback.failure(diagnostics, source: reader(["A.swift": long]))
        #expect(text.utf8.count <= BuildFeedback.maxBytes)
        for n in 1...30 { #expect(text.contains("A.swift:\(n * 10):5: error: problem \(n)\n") || text.hasSuffix("problem \(n)")) }
        #expect(text.contains("  10 | let value"))
        #expect(!text.contains("\(300) | let value"))
    }

    @Test func withoutSourceTheFormatIsOneLineEachAsBefore() {
        let diagnostics = [diag(2, 3, "w", severity: .warning), diag(1, 2, "e", notes: ["n"])]
        #expect(BuildFeedback.failure(diagnostics, source: nil) == "Build failed with 1 error:\nA.swift:1:2: error: e\nA.swift:2:3: warning: w")
        // A file that can't be read still gets its notes, just no source lines.
        #expect(BuildFeedback.failure(diagnostics, source: reader([:])).hasSuffix("A.swift:1:2: error: e\n    note: n\nA.swift:2:3: warning: w"))
    }

    @Test func theHeaderCountsErrorsOnly() {
        #expect(BuildFeedback.failure([diag(1, 1, "a"), diag(2, 1, "b")], source: nil).hasPrefix("Build failed with 2 errors:\n"))
        #expect(BuildFeedback.failure([diag(1, 1, "w", severity: .warning)], source: nil).hasPrefix("Build failed:\n"))
    }
}
