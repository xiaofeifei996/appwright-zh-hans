import Testing
import Foundation
@testable import EditRunKit

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    var result: AgentBuildResult
    private(set) var builtProjects: [UUID] = []
    init(_ result: AgentBuildResult = .succeeded) { self.result = result }
    func build(projectID: UUID) async -> AgentBuildResult { builtProjects.append(projectID); return result }
}

private func makeExecutor(builder: FakeBuilder = FakeBuilder(), automaticName: Bool = false) throws -> (ProjectToolExecutor, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolExecTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T", isAutomaticName: automaticName)
    return (ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { $0 != "no.such.symbol" }),
            store, project)
}

private func diag(_ file: String?, _ line: Int, _ msg: String, _ sev: Diagnostic.Severity = .error) -> Diagnostic {
    Diagnostic(file: file, line: line, column: 3, severity: sev, message: msg)
}

@Suite struct ProjectToolExecutorTests {
    @Test func setAppIconNamesAnAutomaticallyNamedProject() async throws {
        let (exec, store, project) = try makeExecutor(automaticName: true)
        let out = await exec.run(.setAppIcon(symbol: "paintbrush.fill", tint: .blue, name: "Fingerpaint"))
        #expect(out.effect == .setIcon(AppIcon(symbol: "paintbrush.fill", tint: .blue), name: "Fingerpaint"))
        let saved = try store.load(project.id)
        #expect(saved.name == "Fingerpaint" && saved.displayName == "Fingerpaint")
    }

    @Test func setAppIconNeverOverwritesANameTheUserChose() async throws {
        let (exec, store, project) = try makeExecutor(automaticName: true)
        _ = try store.rename(project.id, to: "My Paint")
        let out = await exec.run(.setAppIcon(symbol: "paintbrush.fill", tint: .blue, name: "Fingerpaint"))
        #expect(!out.isError)
        #expect(out.effect == .setIcon(AppIcon(symbol: "paintbrush.fill", tint: .blue), name: nil))
        #expect(try store.load(project.id).displayName == "My Paint")
    }

    @Test func aProjectCreatedByHandKeepsItsNameWhenTheAgentProposesOne() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.setAppIcon(symbol: "paintbrush.fill", tint: .blue, name: "Fingerpaint"))
        #expect(try store.load(project.id).name == "T")
    }

    @Test func setAppIconPersistsAKnownSymbolAndReportsTheIcon() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.setAppIcon(symbol: "cloud.sun.fill", tint: .blue, name: nil))
        #expect(!out.isError)
        let icon = AppIcon(symbol: "cloud.sun.fill", tint: .blue)
        #expect(out.effect == .setIcon(icon, name: nil))
        #expect(try store.load(project.id).icon == icon)
    }

    @Test func setAppIconWithAnUnknownSymbolIsAnErrorAndChangesNothing() async throws {
        let (exec, store, project) = try makeExecutor()
        let before = try store.load(project.id)
        let out = await exec.run(.setAppIcon(symbol: "no.such.symbol", tint: .blue, name: nil))
        #expect(out.isError)
        #expect(out.text.contains("no.such.symbol"))
        #expect(out.effect == .none)
        #expect(try store.load(project.id) == before)
    }

    @Test func listFilesReturnsNamesInFileOrder() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.listFiles)
        #expect(out.text == "App.swift\nContentView.swift\n\nAssets: (no assets)\n\nPackages: (none)\n\nAttachments: (none)")
        #expect(!out.isError)
    }

    @Test func writeFileOnANewNameAppendsToFileOrder() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.writeFile(name: "Model.swift", contents: "struct M {}"))
        #expect(!out.isError)
        #expect(out.effect == .wroteFile(name: "Model.swift", bytes: 11, change: LineDiff.compute(old: nil, new: "struct M {}")))
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift", "Model.swift"])
        #expect(try store.read(file: "Model.swift", in: project.id) == "struct M {}")
    }

    @Test func overwritingKeepsTheOrder() async throws {
        let (exec, store, project) = try makeExecutor()
        let old = try store.read(file: "App.swift", in: project.id)
        let out = await exec.run(.writeFile(name: "App.swift", contents: "// new"))
        #expect(out.effect == .wroteFile(name: "App.swift", bytes: 6, change: LineDiff.compute(old: old, new: "// new")))
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift"])
        #expect(try store.read(file: "App.swift", in: project.id) == "// new")
    }

    @Test func overwritingReportsLinesAddedAndRemovedAgainstTheOldContents() async throws {
        let (exec, _, _) = try makeExecutor()
        _ = await exec.run(.writeFile(name: "Model.swift", contents: "a\nb\nc\n"))
        let out = await exec.run(.writeFile(name: "Model.swift", contents: "a\nB\nc\nd\n"))
        guard case .wroteFile(_, _, let change) = out.effect else { Issue.record("no write effect"); return }
        #expect(change.added == 2)
        #expect(change.removed == 1)
    }

    @Test func writeThatDiffersOnlyByCaseIsAnErrorResult() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.writeFile(name: "app.swift", contents: "x"))
        #expect(out.isError)
        #expect(out.effect == .none)
    }

    @Test func readFileReturnsContents() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.readFile(name: "App.swift"))
        #expect(out.text.contains("@main"))
        #expect(!out.isError)
    }

    @Test func readingAMissingFileIsAnErrorResultNotAThrow() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.readFile(name: "Nope.swift"))
        #expect(out.isError)
        #expect(out.text.contains("Nope.swift"))
    }

    @Test func deleteFileRemovesItAndReportsTheEffect() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.deleteFile(name: "ContentView.swift"))
        #expect(out.effect == .deletedFile(name: "ContentView.swift"))
        #expect(try store.load(project.id).fileOrder == ["App.swift"])
    }

    @Test func deletingAMissingFileIsAnErrorResult() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.deleteFile(name: "Nope.swift"))
        #expect(out.isError)
        #expect(out.effect == .none)
    }

    @Test func successfulBuild() async throws {
        let builder = FakeBuilder(.succeeded)
        let (exec, _, project) = try makeExecutor(builder: builder)
        let out = await exec.run(.build)
        #expect(!out.isError)
        #expect(out.effect == .built(.succeeded))
        #expect(builder.builtProjects == [project.id])
    }

    @Test func failedBuildIsAnErrorWithFormattedDiagnostics() async throws {
        let diags = [diag("ContentView.swift", 7, "cannot convert value")]
        let (exec, _, _) = try makeExecutor(builder: FakeBuilder(.failed(diags)))
        let out = await exec.run(.build)
        #expect(out.isError)
        #expect(out.text.contains("ContentView.swift:7:3: error: cannot convert value"))
        #expect(out.effect == .built(.failed(diags)))
    }

    @Test func unavailableBuildIsAnErrorCarryingTheReason() async throws {
        let (exec, _, _) = try makeExecutor(builder: FakeBuilder(.unavailable("busy")))
        let out = await exec.run(.build)
        #expect(out.isError)
        #expect(out.text.contains("busy"))
        #expect(out.effect == .built(.unavailable("busy")))
    }
}

@Suite struct BuildFeedbackTests {
    @Test func formatsFileLineColumnSeverityMessage() {
        #expect(BuildFeedback.format([diag("A.swift", 2, "boom")]) == "A.swift:2:3: error: boom")
    }

    @Test func aNilFilePrintsAsUnknown() {
        #expect(BuildFeedback.format([diag(nil, 0, "link failed")]) == "<unknown>:0:3: error: link failed")
    }

    @Test func errorsComeBeforeWarnings() {
        let lines = BuildFeedback.format([diag("A.swift", 1, "w", .warning), diag("A.swift", 2, "e")])
            .split(separator: "\n").map(String.init)
        #expect(lines == ["A.swift:2:3: error: e", "A.swift:1:3: warning: w"])
    }

    @Test func capsAtThirtyAndReportsTheRemainder() {
        let diags = (1...37).map { diag("A.swift", $0, "e\($0)") }
        let lines = BuildFeedback.format(diags).split(separator: "\n").map(String.init)
        #expect(lines.count == 31)
        #expect(lines[29] == "A.swift:30:3: error: e30")
        #expect(lines[30] == "… and 7 more")
    }

    @Test func exactlyThirtyHasNoMoreLine() {
        let diags = (1...30).map { diag("A.swift", $0, "e") }
        #expect(!BuildFeedback.format(diags).contains("more"))
    }
}

@Suite struct ProjectToolExecutorEditTests {
    @Test func anEditGivesTheSameResultShapeAsAWrite() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.writeFile(name: "A.swift", contents: "let a = 1\nlet b = 2\n"))
        let out = await exec.run(.editFile(name: "A.swift", edits: [FileEdit(oldText: "b = 2", newText: "b = 3")]))
        let after = "let a = 1\nlet b = 3\n"
        #expect(!out.isError)
        #expect(out.text == "Wrote A.swift (\(after.utf8.count) bytes).")
        #expect(out.effect == .wroteFile(name: "A.swift", bytes: after.utf8.count,
                                         change: LineDiff.compute(old: "let a = 1\nlet b = 2\n", new: after)))
        #expect(try store.read(file: "A.swift", in: project.id) == after)
    }

    @Test func editingAMissingFileSaysToUseWriteFile() async throws {
        let (exec, _, _) = try makeExecutor()
        let out = await exec.run(.editFile(name: "Nope.swift", edits: [FileEdit(oldText: "a", newText: "b")]))
        #expect(out.isError)
        #expect(out.effect == .none)
        #expect(out.text.contains("write_file"))
    }

    @Test func aFailedEditLeavesTheFileUntouched() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.writeFile(name: "A.swift", contents: "one\ntwo\n"))
        let out = await exec.run(.editFile(name: "A.swift", edits: [FileEdit(oldText: "one", newText: "1"),
                                                                    FileEdit(oldText: "three", newText: "3")]))
        #expect(out.isError)
        #expect(out.effect == .none)
        #expect(out.text.contains("Edit 2"))
        #expect(try store.read(file: "A.swift", in: project.id) == "one\ntwo\n")
    }
}

@Suite struct ProjectToolExecutorBuildSourceTests {
    @Test func aFailedBuildShowsTheFailingLineFromTheProjectFile() async throws {
        let builder = FakeBuilder(.failed([Diagnostic(file: "A.swift", line: 2, column: 5, severity: .error, message: "boom")]))
        let (exec, _, _) = try makeExecutor(builder: builder)
        _ = await exec.run(.writeFile(name: "A.swift", contents: "let a = 1\nlet b = c\nlet d = 2\n"))
        let out = await exec.run(.build)
        #expect(out.isError)
        #expect(out.text.hasPrefix("Build failed with 1 error:\nA.swift:2:5: error: boom\n"))
        #expect(out.text.contains("  2 | let b = c\n    |     ^"))
    }
}
