import Testing
@testable import EditRunKit

@Suite struct DiagnosticsParserTests {
    let snap = "/var/Caches/Build/abc/src"

    @Test func parsesErrorAndWarning() {
        let log = """
        \(snap)/App.swift:3:7: error: cannot find 'x' in scope
        \(snap)/ContentView.swift:10:1: warning: unused variable
        """
        let d = DiagnosticsParser.parse(log: log, snapshotDir: snap)
        #expect(d == [
            Diagnostic(file: "App.swift", line: 3, column: 7, severity: .error, message: "cannot find 'x' in scope"),
            Diagnostic(file: "ContentView.swift", line: 10, column: 1, severity: .warning, message: "unused variable"),
        ])
    }

    @Test func messageMayContainColons() {
        let d = DiagnosticsParser.parse(log: "\(snap)/A.swift:1:2: error: expected ':' in type: got 4:5: oops", snapshotDir: snap)
        #expect(d.first?.message == "expected ':' in type: got 4:5: oops")
        #expect(d.first?.line == 1 && d.first?.column == 2)
    }

    @Test func pathWithSpaces() {
        let d = DiagnosticsParser.parse(log: "\(snap)/My File.swift:4:5: error: bad", snapshotDir: snap)
        #expect(d.first?.file == "My File.swift")
    }

    @Test func unknownLocationHasNoFile() {
        let d = DiagnosticsParser.parse(log: "<unknown>:0: error: something global", snapshotDir: snap)
        #expect(d == [Diagnostic(file: nil, line: 0, column: 0, severity: .error, message: "something global")])
    }

    @Test func sdkInterfaceDiagnosticsKeepPathInMessageWithNoFile() {
        let path = "/SDK/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64.swiftinterface"
        let d = DiagnosticsParser.parse(log: "\(path):12:3: error: boom", snapshotDir: snap)
        #expect(d.count == 1)
        #expect(d[0].file == nil)
        #expect(d[0].message.contains(path) && d[0].message.contains("boom"))
    }

    @Test func notesAttachToPrecedingDiagnostic() {
        let log = """
        \(snap)/A.swift:1:1: error: ambiguous use of 'f'
        \(snap)/A.swift:5:1: note: found this candidate
        \(snap)/A.swift:9:1: note: found another candidate
        """
        let d = DiagnosticsParser.parse(log: log, snapshotDir: snap)
        #expect(d.count == 1)
        #expect(d[0].notes == ["found this candidate", "found another candidate"])
    }

    @Test func ignoresNoiseAndSourceSnippets() {
        let log = """
        run #1 in this process
        \(snap)/A.swift:1:1: error: bad
            let x = 
                ^
        frontend exit 1
        """
        #expect(DiagnosticsParser.parse(log: log, snapshotDir: snap).count == 1)
    }

    @Test func collapsesDuplicates() {
        let line = "\(snap)/A.swift:1:1: error: bad"
        #expect(DiagnosticsParser.parse(log: [line, line, line].joined(separator: "\n"), snapshotDir: snap).count == 1)
    }

    @Test func noteWithoutPrecedingDiagnosticIsDropped() {
        #expect(DiagnosticsParser.parse(log: "\(snap)/A.swift:1:1: note: orphan", snapshotDir: snap).isEmpty)
    }
}
