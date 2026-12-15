import Testing
import Foundation
@testable import EditRunKit

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func endTurn() -> ScriptedBackend.Step {
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-sonnet-5-5"))
}

private func composedText(_ request: ScriptedBackend.Request) -> String {
    request.messages.last { message in
        message.role == .user && message.content.contains { if case .text(let t) = $0 { t.contains("The project currently contains") } else { false } }
    }?.content.compactMap { block -> String? in
        if case .text(let text) = block { text } else { nil }
    }.joined(separator: "\n") ?? ""
}

@MainActor @Suite struct AgentChatBuildSettingsTests {
    private func makeChat(settings: BuildSettings = .default) throws -> (AgentChat, ScriptedBackend, ProjectStore, Project) {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatBuild-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        try store.setBuildSettings(project.id, settings)
        let backend = ScriptedBackend(Array(repeating: endTurn(), count: 4))
        let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        return (chat, backend, store, project)
    }

    @Test func theFirstMessageCarriesNoSettingsNoteBecauseThePromptStatesThem() async throws {
        let (chat, backend, _, _) = try makeChat(settings: BuildSettings(optimization: .release))
        try await chat.send("hi", model: "claude-sonnet-5-5")
        #expect(!composedText(try #require(backend.requests.first)).contains("Build settings changed"))
    }

    @Test func aSettingChangedBetweenRequestsIsReportedOnTheNextMessageOnly() async throws {
        let (chat, backend, store, project) = try makeChat()
        try await chat.send("one", model: "claude-sonnet-5-5")
        try store.setBuildSettings(project.id, BuildSettings(swiftMode: .six, customFlags: ["SHOW_X"]))
        try await chat.send("two", model: "claude-sonnet-5-5")
        let second = composedText(try #require(backend.requests.last))
        #expect(second.contains("Build settings changed: Swift 6 language mode, complete strict concurrency"))
        #expect(second.contains("custom flags SHOW_X"))
        try await chat.send("three", model: "claude-sonnet-5-5")
        #expect(!composedText(try #require(backend.requests.last)).contains("Build settings changed"))
    }

    @Test func theFrozenSystemPromptIsNotRewrittenWhenSettingsChange() async throws {
        let (chat, backend, store, project) = try makeChat()
        try await chat.send("one", model: "claude-sonnet-5-5")
        try store.setBuildSettings(project.id, BuildSettings(optimization: .release))
        try await chat.send("two", model: "claude-sonnet-5-5")
        #expect(backend.requests.first?.system == backend.requests.last?.system)
    }
}

@MainActor @Suite struct AgentChatOwnSettingChangeTests {
    @Test func aSettingTheAgentChangedItselfIsNotReportedAgainOnTheNextMessage() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatOwn-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let change = AgentTurn(content: [.toolUse(id: "t1", name: "set_build_setting",
                                                  input: try JSONValue.parse(#"{"key":"optimization","value":"release"}"#), rawInput: #"{"key":"optimization","value":"release"}"#)],
                               stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-sonnet-5-5")
        let backend = ScriptedBackend([.turn(change), endTurn(), endTurn()])
        let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        try await chat.send("make it fast", model: "claude-sonnet-5-5")
        #expect(try store.load(project.id).build.optimization == .release)
        try await chat.send("thanks", model: "claude-sonnet-5-5")
        #expect(!composedText(try #require(backend.requests.last)).contains("Build settings changed"))
    }
}

@MainActor @Suite struct AgentChatRetryBuildSettingsTests {
    @Test func aSettingTheUserChangedBeforeRetryIsStillReportedOnTheNextMessage() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatRetry-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let failure: ScriptedBackend.Step = .failure(AgentError.http(status: 500, body: "server broke"))
        let backend = ScriptedBackend([failure, endTurn(), endTurn()])
        let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        let failed = try await chat.send("one", model: "claude-sonnet-5-5")
        #expect(failed.outcome == "api_error")
        try store.setBuildSettings(project.id, BuildSettings(optimization: .release))
        try await chat.retryFailed()
        try await chat.send("two", model: "claude-sonnet-5-5")
        #expect(composedText(try #require(backend.requests.last)).contains("Build settings changed: "))
        #expect(composedText(try #require(backend.requests.last)).contains("release optimization (-O)"))
    }
}
