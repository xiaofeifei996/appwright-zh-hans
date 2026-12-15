import Testing
import Foundation
@testable import EditRunKit

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let signedThinking = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"thinking","thinking":"plan","signature":"U0lHTkVE"}"#))

private func step(_ content: [ContentBlock], _ stop: StopReason) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(input: 100), servedModel: "claude-sonnet-5-5"))
}
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}

/// The messages array as sent, without `cache_control` (the marker legitimately moves to the newest block each turn).
private func wireMessages(_ request: ScriptedBackend.Request) throws -> [JSONValue] {
    let urlRequest = try ClaudeRequest.make(apiKey: "sk-test", model: .sonnet, system: request.system,
                                            messages: request.messages, tools: request.tools)
    let body = try JSONValue.parse(try #require(urlRequest.httpBody))
    guard case .array(let messages)? = body["messages"] else { throw AgentError.invalidResponse("no messages") }
    return messages.map(withoutCacheControl)
}

private func withoutCacheControl(_ value: JSONValue) -> JSONValue {
    switch value {
    case .object(let members): .object(members.filter { $0.key != "cache_control" }.map { .init(key: $0.key, value: withoutCacheControl($0.value)) })
    case .array(let items): .array(items.map(withoutCacheControl))
    default: value
    }
}

@MainActor @Suite struct AgentRunnerPrefixStabilityTests {
    @Test func everyTurnOfARequestResendsThePreviousTurnsMessagesByteForByte() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("PrefixStable-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let first: [ScriptedBackend.Step] = [
            step([signedThinking, call("w1", "write_file", #"{"name":"ContentView.swift","contents":"// one\n// two\n"}"#)], .toolUse),
            step([signedThinking, call("r1", "read_file", #"{"name":"ContentView.swift"}"#), call("b1", "build", "{}")], .toolUse),
            step([signedThinking, .text("Done.")], .endTurn),
        ]
        let second: [ScriptedBackend.Step] = [
            step([signedThinking, call("e2", "edit_file", #"{"name":"ContentView.swift","edits":[{"old_text":"// two","new_text":"// 2"}]}"#)], .toolUse),
            step([signedThinking, call("r2", "read_file", #"{"name":"ContentView.swift"}"#)], .toolUse),
            step([signedThinking, call("b2", "build", "{}")], .toolUse),
            step([signedThinking, .text("Done again.")], .endTurn),
        ]
        let backend = ScriptedBackend(first + second)
        let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        try await chat.send("make it", model: "claude-sonnet-5-5")
        let requestStart = try #require(chat.thread).messages.count
        try await chat.send("change it", model: "claude-sonnet-5-5")

        let turns = Array(backend.requests.suffix(second.count))
        #expect(turns.count == 4)
        for request in turns {
            #expect(!Array(request.messages.prefix(requestStart)).containsThinking, "earlier requests' thinking is left out")
        }
        for (earlier, later) in zip(turns, turns.dropFirst()) {
            let a = try wireMessages(earlier), b = try wireMessages(later)
            #expect(b.count > a.count)
            #expect(Array(b.prefix(a.count)) == a, "turn k's messages must be an exact prefix of turn k+1's")
        }
        // The stored thread keeps everything the API copy leaves out.
        let stored = try #require(chat.thread).messages
        #expect(Array(stored.prefix(requestStart)).containsThinking)
        #expect(stored.contains { $0.content.contains { if case .toolUse(_, "write_file", let input, _) = $0 { input?["contents"] == .string("// one\n// two\n") } else { false } } })
    }

    @Test func earlierFileBodiesAreStubbedInWhatTheAPIGets() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("PrefixStable-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let backend = ScriptedBackend([
            step([call("w1", "write_file", #"{"name":"ContentView.swift","contents":"// one\n// two\n"}"#)], .toolUse),
            step([.text("Done.")], .endTurn),
            step([.text("Sure.")], .endTurn),
        ])
        let chat = AgentChat(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        try await chat.send("make it", model: "claude-sonnet-5-5")
        try await chat.send("what is it?", model: "claude-sonnet-5-5")
        let sent = try #require(backend.requests.last).messages
        let write = sent.lazy.flatMap(\.content).compactMap { block -> JSONValue? in
            if case .toolUse(_, "write_file", let input, _) = block { input } else { nil }
        }.first
        #expect(write?["contents"] == .string("[wrote ContentView.swift, 2 lines]"))
    }
}
