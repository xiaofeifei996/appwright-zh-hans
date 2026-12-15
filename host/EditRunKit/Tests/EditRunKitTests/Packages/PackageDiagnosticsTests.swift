import Foundation
import Testing
@testable import EditRunKit

@Suite struct PackageDiagnosticsTests {
    private func step(root: String = "/caches/Packages/o/wordkit/1.0.0") -> PackageBuildStep {
        PackageBuildStep(package: "WordKit", identity: "o/wordkit", tag: "1.0.0", module: "WordKit", kind: .swift, key: "k",
                         directory: URL(fileURLWithPath: "/c/k"), packageRoot: URL(fileURLWithPath: root), sources: [],
                         includeDirectory: nil, headers: [], swiftVersion: 5, settings: [], importPaths: [], clangFlags: [])
    }

    @Test func filesAreShownRelativeToThePackageUnderItsName() {
        let log = "/caches/Packages/o/wordkit/1.0.0/Sources/WordKit/W.swift:12:5: error: cannot find 'x' in scope\n"
        let diagnostics = PackageDiagnostics.diagnostics(log: log, step: step())
        #expect(diagnostics.map(\.file) == ["WordKit/Sources/WordKit/W.swift"])
        #expect(diagnostics.first?.line == 12 && diagnostics.first?.column == 5)
    }

    @Test func aFailureWithNoErrorLineStillSaysWhat() {
        let diagnostics = PackageDiagnostics.diagnostics(log: "", step: step(), exitCode: 3)
        #expect(diagnostics.count == 1)
        #expect(diagnostics[0].severity == .error && diagnostics[0].message.contains("3"))
    }

    @Test func theMessageSaysItIsNotTheUsersCode() {
        #expect(PackageDiagnostics.message(for: step()) == "WordKit failed to compile (not your code).")
    }
}
