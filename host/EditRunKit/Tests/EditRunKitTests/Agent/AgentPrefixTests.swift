import Testing
import Foundation
@testable import EditRunKit

private final class StubBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let signedThinking: JSONValue = .object([
    "type": .string("thinking"),
    // Escapes, a surrogate pair, a control character and a slash: all must come back byte for byte.
    "thinking": .string("line\none \"quoted\" \\ / \u{1F600} \u{01} é"),
    "signature": .string("EqQBCkYIAxgCKkB+/abc=="),
])

private func makeTurn(_ content: [ContentBlock], _ stop: StopReason) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "claude-sonnet-5-5"))
}

private func firstRequest() -> [ScriptedBackend.Step] {
    let write = ContentBlock.toolUse(id: "w1", name: "write_file",
        input: try? JSONValue.parse(#"{"name":"ContentView.swift","contents":"// é 😀"}"#),
        rawInput: #"{"name":"ContentView.swift","contents":"// é 😀"}"#)
    let build = ContentBlock.toolUse(id: "b1", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")
    return [makeTurn([.opaque(signedThinking), write], .toolUse),
            makeTurn([.opaque(signedThinking), build], .toolUse),
            makeTurn([.opaque(signedThinking), .text("Done.")], .endTurn)]
}

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], store: ProjectStore, project: Project,
                      prefix: @escaping @Sendable () -> AgentPrefix = { .current }) -> (AgentChat, ScriptedBackend) {
    let backend = ScriptedBackend(steps)
    let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) }, prefix: prefix)
    return (chat, backend)
}

private func wire(_ request: ScriptedBackend.Request, messages count: Int? = nil) throws -> (system: String, tools: String, messages: String) {
    let messages = Array(request.messages.prefix(count ?? request.messages.count))
    let tail = messages.last?.role == .user ? messages : messages + [AgentMessage(role: .user, content: [.text("x")])]
    let urlRequest = try ClaudeRequest.make(apiKey: "sk-test", model: .sonnet, system: request.system,
                                            messages: tail, tools: request.tools)
    let body = try JSONValue.parse(try #require(urlRequest.httpBody))
    let kept = messages.count
    guard case .array(let all)? = body["messages"] else { throw AgentError.invalidResponse("no messages") }
    return (body["system"]?.serialized() ?? "", body["tools"]?.serialized() ?? "",
            JSONValue.array(Array(all.prefix(kept))).serialized())
}

private let askOne = ContentBlock.toolUse(
    id: "a1", name: "ask_user",
    input: try? JSONValue.parse(#"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false}]}"#),
    rawInput: #"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false}]}"#)

/// Lets the main actor run other work until `condition` holds, with no wall-clock waiting.
@MainActor
private func settle(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<20_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("condition never held")
}

/// A thread whose second request was saved while asking: its own signed thinking is in the current request, which a
/// resume sends. The prefix is then swapped as an app update between the ask and the answer would.
@MainActor
private func threadPausedOnAskWithAChangedPrefix(store: ProjectStore, project: Project) async throws -> AgentThread {
    let (chat, _) = makeChat(firstRequest() + [makeTurn([.opaque(signedThinking), askOne], .toolUse)], store: store, project: project)
    try await chat.send("make a counter", model: "claude-sonnet-5-5")
    let sending = Task { try await chat.send("tweak it", model: "claude-sonnet-5-5") }
    try await settle { chat.pendingAsk != nil }
    let url = AgentChat.threadURL(store: store, projectID: project.id)
    let saved = try Data(contentsOf: url)
    chat.cancel()
    _ = try await sending.value
    var thread = try AgentThreadCodec.decode(saved)
    thread.prefix = AgentPrefix(system: "SYSTEM from an older build", tools: [])
    try AgentChat.write(thread, to: url)
    return thread
}

private func freshStore() throws -> (ProjectStore, Project) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("PrefixTests-\(UUID().uuidString)"))
    return (store, try store.create(name: "T"))
}

@MainActor @Suite struct AgentPrefixTests {
    @Test func aReloadedThreadBuildsTheSameSystemToolsAndEarlierMessages() async throws {
        let (store, project) = try freshStore()
        let (chat, backend) = makeChat(firstRequest(), store: store, project: project)
        try await chat.send("make a counter", model: "claude-sonnet-5-5")
        let before = try wire(try #require(backend.requests.last))
        let priorCount = try #require(chat.thread).messages.count

        let (reloaded, next) = makeChat([makeTurn([.text("ok")], .endTurn)], store: store, project: project)
        try await reloaded.send("tweak it", model: "claude-sonnet-5-5")
        let after = try wire(try #require(next.requests.first), messages: priorCount)

        #expect(after.system == before.system)
        #expect(after.tools == before.tools)
        let sentAfter = try wire(try #require(next.requests.first))
        #expect(sentAfter.messages.hasPrefix(String(after.messages.dropLast())))
        // Earlier requests' thinking is left out of what the API gets (it can't be verified once they are
        // compacted); the stored thread keeps it.
        #expect(!sentAfter.messages.contains("EqQBCkYIAxgCKkB+/abc=="))
        #expect(try #require(reloaded.thread).messages.containsThinking)
    }

    @Test func aThreadKeepsItsFirstSystemPromptAndToolsAfterTheAppChanges() async throws {
        let (store, project) = try freshStore()
        let v1 = AgentPrefix(system: "SYSTEM v1", tools: [ToolSpec(name: "build", description: "v1", inputSchema: .object(["type": .string("object")]))])
        let v2 = AgentPrefix(system: "SYSTEM v2", tools: v1.tools + [ToolSpec(name: "write_asset", description: "new", inputSchema: .object([:]))])
        let (chat, first) = makeChat(firstRequest(), store: store, project: project, prefix: { v1 })
        try await chat.send("make a counter", model: "claude-sonnet-5-5")
        #expect(first.requests.allSatisfy { $0.system == "SYSTEM v1" && $0.tools == v1.tools })

        let (updated, second) = makeChat([makeTurn([.text("ok")], .endTurn)], store: store, project: project, prefix: { v2 })
        try await updated.send("tweak it", model: "claude-sonnet-5-5")
        #expect(second.requests.first?.system == "SYSTEM v1")
        #expect(second.requests.first?.tools == v1.tools)
    }

    @Test func aThreadFrozenBeforeGrepFilesKeepsItsOldToolsAndPrompt() async throws {
        let (store, project) = try freshStore()
        let old = AgentPrefix(system: AgentPrompt.system.replacingOccurrences(of: "grep_files", with: "list_files"),
                              tools: AgentPrefix.current.tools.filter { $0.name != "grep_files" })
        let (chat, _) = makeChat(firstRequest(), store: store, project: project, prefix: { old })
        try await chat.send("make a counter", model: "claude-sonnet-5-5")

        let (updated, next) = makeChat([makeTurn([.text("ok")], .endTurn)], store: store, project: project)
        try await updated.send("tweak it", model: "claude-sonnet-5-5")
        #expect(next.requests.first?.tools == old.tools)
        #expect(next.requests.first?.tools.contains { $0.name == "grep_files" } == false)
        #expect(next.requests.first?.system == old.system)
    }

    @Test func aThreadFileWithoutAPrefixStillLoadsAndUsesTheCurrentOne() async throws {
        let (store, project) = try freshStore()
        let (chat, _) = makeChat(firstRequest(), store: store, project: project)
        try await chat.send("make a counter", model: "claude-sonnet-5-5")
        var thread = try #require(chat.thread)
        thread.prefix = nil
        try AgentChat.write(thread, to: AgentChat.threadURL(store: store, projectID: project.id))

        let v2 = AgentPrefix(system: "SYSTEM v2", tools: [])
        let (updated, next) = makeChat([makeTurn([.text("ok")], .endTurn)], store: store, project: project, prefix: { v2 })
        try await updated.send("tweak it", model: "claude-sonnet-5-5")
        #expect(next.requests.first?.system == "SYSTEM v2")
    }

    @Test func aSignatureRejectionOnAMismatchedThreadIsRetriedWithDropBlockAndTheRequestRecordsIt() async throws {
        let (store, project) = try freshStore()
        let thread = try await threadPausedOnAskWithAChangedPrefix(store: store, project: project)

        let rejection = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation."}}"#
        let transport = FakeTransport([FakeTransport.status(400, body: rejection),
                                       .response(status: 200, headers: ["anthropic-thinking-prefix-mismatch": "system_changed"],
                                                 chunks: [try fixture("text_end_turn")]),
                                       FakeTransport.ok(fixture: try fixture("text_end_turn"))])
        let claude = ClaudeBackend(apiKey: "sk-ant-TEST", model: .sonnet, transport: transport)
        let reloaded = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                                 backend: { _ in claude }, clock: { Date(timeIntervalSince1970: 5_000) })
        try reloaded.load()
        let summary = try #require(try await reloaded.answer([AgentAnswer(questionID: "q1", choice: "Dark")]))

        // 400, then the drop-block retry; the text-only reply is an answer, so there is no "build it" nudge.
        #expect(transport.requests.count == 2)
        #expect(!["new_chat_needed", "api_error"].contains(summary.outcome))
        let dropped = summary.log.compactMap { entry -> String? in
            if case .thinkingDropped(let detail) = entry.kind { detail } else { nil }
        }
        #expect(dropped.count == 1 && dropped[0].contains("system_changed"))
        // The thread keeps its history, thinking blocks included: nothing was stripped locally.
        let after = try #require(reloaded.thread)
        #expect(after.messages.prefix(thread.messages.count).elementsEqual(thread.messages))
    }

    @Test func onceAThreadNeededTheDropEveryLaterRequestSendsItOnTheFirstTryEvenAfterAReload() async throws {
        let (store, project) = try freshStore()
        _ = try await threadPausedOnAskWithAChangedPrefix(store: store, project: project)

        let rejection = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block."}}"#
        let ok = { FakeTransport.ok(fixture: try! fixture("text_end_turn")) }
        let tools = { FakeTransport.ok(fixture: try! fixture("thinking_two_parallel_tool_uses")) }
        // The answer: 400, retry. Each later request: a thinking turn with tool calls, then a reply whose request carries
        // that request's own thinking. Earlier requests' thinking is never sent, so only those second turns can drop.
        let transport = FakeTransport([FakeTransport.status(400, body: rejection), ok(), tools(), ok(), tools(), ok()])
        let claude = ClaudeBackend(apiKey: "sk-ant-TEST", model: .sonnet, transport: transport)
        func openChat() -> AgentChat {
            AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                      backend: { _ in claude }, clock: { Date(timeIntervalSince1970: 5_000) })
        }
        let first = openChat()
        try first.load()
        _ = try await first.answer([AgentAnswer(questionID: "q1", choice: "Dark")])
        #expect(transport.requests.count == 2)
        #expect(try #require(first.thread).dropsMismatchedThinking)

        func dropsOnFirstTry(_ request: URLRequest) throws -> Bool {
            let body = try JSONValue.parse(try #require(request.httpBody))
            return body["thinking"]?["block_binding"] != nil
        }
        try await first.send("again", model: "claude-sonnet-5-5")
        #expect(transport.requests.count == 4)
        #expect(try dropsOnFirstTry(transport.requests[3]))

        let reloaded = openChat()
        try await reloaded.send("and again", model: "claude-sonnet-5-5")
        #expect(transport.requests.count == 6)
        #expect(try dropsOnFirstTry(transport.requests[5]))
        // Only the first drop is logged; later requests drop silently.
        let summaries = try #require(reloaded.thread).requests
        #expect(summaries.last?.log.contains { if case .thinkingDropped = $0.kind { true } else { false } } == false)
    }

    @Test func aThreadThatNeverNeededTheDropDoesNotSendIt() async throws {
        let (store, project) = try freshStore()
        let (chat, _) = makeChat(firstRequest(), store: store, project: project)
        try await chat.send("make a counter", model: "claude-sonnet-5-5")
        #expect(try #require(chat.thread).dropsMismatchedThinking == false)
    }
}

@Suite struct AgentPrefixEditFileTests {
    @Test func aNewThreadIsOfferedEditFileAndToldWhenToUseIt() {
        let prefix = AgentPrefix.current
        #expect(prefix.tools.contains { $0.name == "edit_file" })
        #expect(prefix.system.contains("Use edit_file to change existing files"))
        #expect(!prefix.system.contains("limited number of builds"))
    }
}
