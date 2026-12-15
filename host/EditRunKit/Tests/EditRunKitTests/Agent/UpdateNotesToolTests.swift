import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func makeExecutor() throws -> (ProjectToolExecutor, ProjectStore, Project) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("UpdateNotes-\(UUID().uuidString)"))
    let project = try store.create(name: "N")
    return (ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true }), store, project)
}

@Suite struct UpdateNotesToolTests {
    @Test func validatorAcceptsNotesUpToTheCap() {
        let call = ToolValidator.validate(name: "update_notes", input: obj(#"{"contents":"Purpose: tides."}"#))
        #expect(call == .success(.updateNotes("Purpose: tides.")))
    }

    @Test func validatorRejectsNotesOverTheCapWithAMessageTheModelCanActOn() {
        let big = String(repeating: "a", count: ProjectNotes.maxBytes + 1)
        guard case .failure(let error) = ToolValidator.validate(name: "update_notes", input: obj(#"{"contents":"\#(big)"}"#)) else {
            Issue.record("expected failure"); return
        }
        #expect(error.message.contains("4096") && error.message.contains("shorter"))
    }

    @Test func executorWritesTheFileAndReportsTheEffect() async throws {
        let (exec, store, project) = try makeExecutor()
        let out = await exec.run(.updateNotes("Purpose: tides."))
        #expect(!out.isError)
        #expect(out.effect == .updatedNotes)
        #expect(ProjectNotes(projectDir: store.directory(project.id)).read() == "Purpose: tides.")
    }

    @Test func emptyContentsClearTheNotes() async throws {
        let (exec, store, project) = try makeExecutor()
        _ = await exec.run(.updateNotes("x"))
        let out = await exec.run(.updateNotes(""))
        #expect(!out.isError)
        #expect(ProjectNotes(projectDir: store.directory(project.id)).read() == nil)
    }

    @Test func theLogEntryRoundTripsThroughCodable() throws {
        let entry = AgentLogEntry(id: 3, kind: .updatedNotes)
        let decoded = try JSONDecoder().decode(AgentLogEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
    }

    @Test func theFeedRowSaysUpdatedProjectNotes() {
        let rows = AgentLogPresentation.rows(from: [AgentLogEntry(id: 0, kind: .toolCall(name: "update_notes")),
                                                    AgentLogEntry(id: 1, kind: .updatedNotes)], phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Updated project notes"])
    }

    @Test func theRunFilesSummarizeIt() {
        #expect(AgentProgressLine.event(.updatedNotes) == "updated project notes")
    }
}
