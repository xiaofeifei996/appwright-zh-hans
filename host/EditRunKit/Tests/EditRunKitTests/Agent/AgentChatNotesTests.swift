import Testing
import Foundation
@testable import EditRunKit

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func endTurn() -> ScriptedBackend.Step {
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-sonnet-5-5"))
}

@MainActor
private func makeChat(store: ProjectStore, project: Project, steps: Int = 3) -> (AgentChat, ScriptedBackend) {
    let backend = ScriptedBackend(Array(repeating: endTurn(), count: steps))
    return (AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                      backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) }), backend)
}

private func freshStore() throws -> (ProjectStore, Project) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatNotes-\(UUID().uuidString)"))
    return (store, try store.create(name: "T"))
}

private func firstUserText(_ request: ScriptedBackend.Request) -> String {
    request.messages.first { $0.role == .user }?.content.compactMap { block -> String? in
        if case .text(let text) = block { text } else { nil }
    }.joined(separator: "\n") ?? ""
}

private func lastUserText(_ request: ScriptedBackend.Request) -> String {
    // The runner may append a nudge after the prompt, so take the last composed message.
    request.messages.last { message in
        message.role == .user && message.content.contains { if case .text(let t) = $0 { t.contains("The project currently contains") } else { false } }
    }?.content.compactMap { block -> String? in
        if case .text(let text) = block { text } else { nil }
    }.joined(separator: "\n") ?? ""
}

@MainActor @Suite struct AgentChatNotesTests {
    @Test func aNewChatsFirstMessageCarriesTheProjectNotes() async throws {
        let (store, project) = try freshStore()
        try ProjectNotes(projectDir: store.directory(project.id)).write("Purpose: tides.")
        let (chat, backend) = makeChat(store: store, project: project)
        try await chat.send("tweak it", model: "claude-sonnet-5-5")
        let text = firstUserText(try #require(backend.requests.first))
        #expect(text.contains("Project notes:\nPurpose: tides."))
    }

    @Test func noNotesFileMeansNoSection() async throws {
        let (store, project) = try freshStore()
        let (chat, backend) = makeChat(store: store, project: project)
        try await chat.send("tweak it", model: "claude-sonnet-5-5")
        #expect(!firstUserText(try #require(backend.requests.first)).contains("Project notes:"))
    }

    @Test func eachRequestReadsTheNotesFreshSoUserEditsApplyToTheNextOne() async throws {
        let (store, project) = try freshStore()
        let notes = ProjectNotes(projectDir: store.directory(project.id))
        try notes.write("v1")
        let (chat, backend) = makeChat(store: store, project: project)
        try await chat.send("one", model: "claude-sonnet-5-5")
        try notes.write("v2")
        try await chat.send("two", model: "claude-sonnet-5-5")
        #expect(lastUserText(try #require(backend.requests.last)).contains("Project notes:\nv2"))
        #expect(!lastUserText(try #require(backend.requests.last)).contains("v1"))
    }

    @Test func theSystemPromptAndToolsAreIdenticalWithAndWithoutNotes() async throws {
        let (store, project) = try freshStore()
        let (plain, plainBackend) = makeChat(store: store, project: project)
        try await plain.send("go", model: "claude-sonnet-5-5")
        let (store2, project2) = try freshStore()
        try ProjectNotes(projectDir: store2.directory(project2.id)).write("Purpose: tides.")
        let (noted, notedBackend) = makeChat(store: store2, project: project2)
        try await noted.send("go", model: "claude-sonnet-5-5")
        let a = try #require(plainBackend.requests.first), b = try #require(notedBackend.requests.first)
        #expect(a.system == b.system)
        #expect(a.tools == b.tools)
    }
}
