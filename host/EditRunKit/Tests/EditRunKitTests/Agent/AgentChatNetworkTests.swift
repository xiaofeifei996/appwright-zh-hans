import Testing
import Foundation
@testable import EditRunKit

private struct FakeBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func network(_ id: String, _ domain: String = "komga.local:25600") -> ContentBlock {
    call(id, "request_network_access", #"{"domain":"\#(domain)","reason":"Read your comics."}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))
private let opus = "claude-opus-5-5"

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], store existing: (ProjectStore, Project)? = nil)
    throws -> (AgentChat, ProjectStore, Project, ScriptedBackend) {
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatNet-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let backend = ScriptedBackend(steps)
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
    return (chat, store, project, backend)
}

@MainActor
private func settle(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<20_000 {
        if condition() { return }
        await Task.yield()
    }
    throw SettleTimeout()
}
private struct SettleTimeout: Error {}

private func toolResults(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

private func choose(_ batch: AgentQuestionBatch, _ choice: String) -> [AgentAnswer] {
    batch.questions.map { AgentAnswer(questionID: $0.id, choice: choice) }
}

@MainActor @Suite struct AgentChatNetworkTests {
    @Test func allowSavesTheDomainToTheProjectAndTheAgentHearsApproved() async throws {
        let (chat, store, project, backend) = try makeChat([tools(network("n1")), tools(build("b1")), done])
        let sending = Task { try await chat.send("comics", model: opus) }
        try await settle { chat.pendingAsk != nil }
        let batch = try #require(chat.pendingAsk)
        #expect(batch.approval?.domain == "komga.local:25600")
        #expect(try store.load(project.id).allowedDomains.isEmpty)

        try await chat.answer(choose(batch, RequestNetworkAccess.allow))
        let summary = try await sending.value

        #expect(try store.load(project.id).allowedDomains == ["komga.local:25600"])
        #expect(toolResults(backend.requests.dropFirst().first?.messages.last).first?.text.hasPrefix("approved") == true)
        #expect(summary.log.contains { $0.kind == .networkAccess(domain: "komga.local:25600", approved: true) })
    }

    @Test func dontAllowLeavesTheListAloneAndTheAgentHearsDenied() async throws {
        let (chat, store, project, backend) = try makeChat([tools(network("n1")), tools(build("b1")), done])
        let sending = Task { try await chat.send("comics", model: opus) }
        try await settle { chat.pendingAsk != nil }
        try await chat.answer(choose(try #require(chat.pendingAsk), RequestNetworkAccess.deny))
        _ = try await sending.value

        #expect(try store.load(project.id).allowedDomains.isEmpty)
        #expect(toolResults(backend.requests.dropFirst().first?.messages.last).first?.text.hasPrefix("denied") == true)
    }

    @Test func aRelaunchedChatShowsTheApprovalAndAnsweringResumesTheSameRequest() async throws {
        let (first, store, project, _) = try makeChat([tools(network("n1")), done])
        let sending = Task { try await first.send("comics", model: opus) }
        try await settle { first.pendingAsk != nil }
        let threadURL = AgentChat.threadURL(store: store, projectID: project.id)
        let saved = try Data(contentsOf: threadURL)  // the app is killed here
        first.cancel()
        _ = try await sending.value
        try saved.write(to: threadURL)

        let (chat, _, _, backend) = try makeChat([tools(build("b1")), done], store: (store, project))
        try chat.load()
        let batch = try #require(chat.pendingAsk)
        #expect(batch.approval == NetworkApproval(domain: "komga.local:25600", reason: "Read your comics.", isLocal: true))
        #expect(chat.isAwaitingAnswer)

        let summary = try #require(try await chat.answer(choose(batch, RequestNetworkAccess.allow)))
        #expect(summary.outcome == "succeeded")
        #expect(try store.load(project.id).allowedDomains == ["komga.local:25600"])
        #expect(toolResults(backend.requests.first?.messages.last).first?.text.hasPrefix("approved") == true)
        #expect(summary.log.contains { $0.kind == .networkAccess(domain: "komga.local:25600", approved: true) })
        #expect(summary.questions == nil)
        #expect(chat.pendingAsk == nil && chat.thread?.pendingRequest == nil)
    }

    @Test func cancellingARelaunchedApprovalClosesTheCallAsNotRun() async throws {
        let (first, store, project, _) = try makeChat([tools(network("n1")), done])
        let sending = Task { try await first.send("comics", model: opus) }
        try await settle { first.pendingAsk != nil }
        let threadURL = AgentChat.threadURL(store: store, projectID: project.id)
        let saved = try Data(contentsOf: threadURL)
        first.cancel()
        _ = try await sending.value
        try saved.write(to: threadURL)

        let (chat, _, _, _) = try makeChat([done], store: (store, project))
        try chat.load()
        chat.cancel()
        #expect(chat.pendingAsk == nil)
        #expect(toolResults(chat.thread?.messages.last).first?.text == AgentRunner.notRun)
        #expect(try store.load(project.id).allowedDomains.isEmpty)
    }

    @Test func theNextRequestTellsTheAgentWhichDomainsAreApproved() async throws {
        let (chat, store, project, backend) = try makeChat([tools(build("b1")), done, tools(build("b2")), done])
        try await chat.send("first", model: opus)
        try store.approveDomain("api.open-meteo.com", in: project.id)
        try await chat.send("second", model: opus)

        let lastUser = try #require(backend.requests.last?.messages.first { $0.role == .user && texts($0).contains("second") })
        #expect(texts(lastUser).contains("Approved domains: api.open-meteo.com"))
    }
}

private func texts(_ message: AgentMessage?) -> String {
    (message?.content ?? []).compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
}
