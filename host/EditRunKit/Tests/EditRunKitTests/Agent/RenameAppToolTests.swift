import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func makeExecutor(automaticName: Bool) throws -> (ProjectToolExecutor, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("RenameAppTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "Old Name", isAutomaticName: automaticName)
    return (ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true }),
            store, project)
}

@Suite struct RenameAppToolTests {
    @Test func renamesAProjectTheUserNamed() async throws {
        let (exec, store, project) = try makeExecutor(automaticName: false)
        let out = await exec.run(.renameApp(name: "Tides"))
        #expect(!out.isError)
        #expect(out.text == "Renamed to Tides.")
        #expect(out.effect == .renamedApp(name: "Tides"))
        let saved = try store.load(project.id)
        #expect(saved.name == "Tides" && saved.displayName == "Tides")
    }

    @Test func renamesAnAutomaticallyNamedProjectAndClearsTheFlag() async throws {
        let (exec, store, project) = try makeExecutor(automaticName: true)
        _ = await exec.run(.renameApp(name: "Tides"))
        let saved = try store.load(project.id)
        #expect(saved.displayName == "Tides")
        #expect(!saved.nameIsAutomatic)
    }

    @Test func reportsAnUnchangedNameWithoutAFeedEffect() async throws {
        let (exec, _, _) = try makeExecutor(automaticName: false)
        let out = await exec.run(.renameApp(name: "Old Name"))
        #expect(!out.isError)
        #expect(out.text.contains("already"))
        #expect(out.effect == .none)
    }

    @Test func validatorCleansTheName() {
        let call = ToolValidator.validate(name: "rename_app", input: obj(#"{"name":"  \"Tides\" 🌊 "}"#))
        #expect(call == .success(.renameApp(name: "Tides")))
    }

    @Test func validatorCapsALongName() {
        let call = ToolValidator.validate(name: "rename_app", input: obj(#"{"name":"Extraordinarily Long Name"}"#))
        guard case .success(.renameApp(let name)) = call else { Issue.record("expected success"); return }
        #expect(name.count <= AgentAppName.maxLength)
    }

    @Test func validatorRejectsANameThatCleansToNothingAndNamesTheRule() {
        let result = ToolValidator.validate(name: "rename_app", input: obj(#"{"name":" \"🔥\" "}"#))
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.message.contains("\(AgentAppName.maxLength)") || error.message.contains("plain words"))
    }

    @Test func promptLimitsRenamingToExplicitRequests() {
        #expect(AgentPrompt.system.contains("Only call rename_app when the user explicitly asks"))
        #expect(AgentPrompt.system.contains("Never rename on your own initiative"))
    }

    @Test func renamedFeedKindRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(AgentLogEntry(id: 3, kind: .renamedApp(name: "Tides")))
        #expect(try JSONDecoder().decode(AgentLogEntry.self, from: data).kind == .renamedApp(name: "Tides"))
    }

    @Test func feedRowReadsRenamedTo() {
        let rows = AgentLogPresentation.rows(from: [AgentLogEntry(id: 0, kind: .renamedApp(name: "Tides"))], phase: .idle)
        #expect(rows.first?.title == "Renamed to Tides")
    }
}
