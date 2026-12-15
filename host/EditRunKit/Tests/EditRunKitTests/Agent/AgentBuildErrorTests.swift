import Testing
@testable import EditRunKit

@Suite struct AgentBuildErrorTests {
    private static let snap = "/var/mobile/Caches/Build/abc/src"
    /// A compiler log shaped like the real frontend output: source snippets, notes, warnings between the errors.
    private static let log = """
    \(snap)/ContentView.swift:12:9: warning: variable 'count' was never mutated; consider changing to 'let'
        var count = 0
        ~~~ ^
    \(snap)/ContentView.swift:20:17: error: cannot find 'tittle' in scope
            Text(tittle)
                 ^~~~~~
    \(snap)/ContentView.swift:20:17: note: did you mean 'title'?
    \(snap)/Model.swift:5:30: error: type 'Item' does not conform to protocol 'Codable'
    \(snap)/Model.swift:41:2: warning: unused result
    \(snap)/App.swift:8:5: error: expected '}' in struct
    \(snap)/App.swift:30:1: error: extraneous '}' at top level
    """

    private func diagnostics() -> [Diagnostic] { DiagnosticsParser.parse(log: Self.log, snapshotDir: Self.snap) }

    @Test func keepsOnlyTheFirstThreeErrorsInSourceOrder() {
        let errors = AgentBuildError.first(diagnostics())
        #expect(errors.count == 3)
        #expect(errors.map(\.file) == ["ContentView.swift", "Model.swift", "App.swift"])
    }

    @Test func preservesLineColumnAndMessage() {
        let first = AgentBuildError.first(diagnostics())[0]
        #expect(first == AgentBuildError(file: "ContentView.swift", line: 20, column: 17, message: "cannot find 'tittle' in scope"))
    }

    @Test func dropsWarnings() {
        let warningsOnly = diagnostics().filter { $0.severity == .warning }
        #expect(!warningsOnly.isEmpty)
        #expect(AgentBuildError.first(warningsOnly).isEmpty)
    }

    @Test func aFailureWithNoDiagnosticsYieldsNoErrors() {
        #expect(AgentBuildError.first([]).isEmpty)
    }

    @Test func aDiagnosticWithoutAFileKeepsAnEmptyLocation() {
        let link = Diagnostic(file: nil, line: 0, column: 0, severity: .error, message: "Linking failed.")
        #expect(AgentBuildError.first([link]) == [AgentBuildError(file: nil, line: 0, column: 0, message: "Linking failed.")])
    }

    @Test func displayNameIsTheLastPathComponent() {
        let nested = Diagnostic(file: "Views/Row.swift", line: 1, column: 2, severity: .error, message: "bad")
        #expect(AgentBuildError.first([nested])[0].file == "Row.swift")
    }
}
