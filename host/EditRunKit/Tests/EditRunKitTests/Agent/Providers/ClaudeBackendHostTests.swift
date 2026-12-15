import Testing
import Foundation
@testable import EditRunKit

private let key = "ds-HOST-SENTINEL"
private let deepSeekModel = ModelMetadataTable.resolve(provider: .deepseek, id: "deepseek-flash")
private let customModel = ModelMetadataTable.resolve(provider: .custom, id: "local-claude")
private let customEndpoint = ClaudeEndpoint.custom(URL(string: "http://192.168.1.20:4000")!)

private let thinking = ContentBlock.opaque(.object(["type": .string("thinking"), "thinking": .string("hm"), "signature": .string("c2ln")]))
private let threadWithThinking = [
    AgentMessage(role: .user, content: [.text("hi")]),
    AgentMessage(role: .assistant, content: [thinking, .toolUse(id: "t1", name: "list_files", input: .object([:]), rawInput: "{}")]),
    AgentMessage(role: .user, content: [.toolResult(toolUseID: "t1", text: "A.swift", isError: false)]),
]

private func body(_ request: URLRequest) -> String { String(decoding: request.httpBody ?? Data(), as: UTF8.self) }

private func endTurn() throws -> FakeTransport.Reply { FakeTransport.ok(fixture: try fixture("text_end_turn")) }

@Suite struct ClaudeBackendHostTests {
    @Test(arguments: [(ClaudeEndpoint.deepSeek, deepSeekModel), (customEndpoint, customModel)])
    func otherHostsGetNoAnthropicOnlyExtras(endpoint: ClaudeEndpoint, model: AgentModel) throws {
        for drop in [false, true] {
            let request = try ClaudeRequest.make(apiKey: key, model: model, system: "S", messages: threadWithThinking,
                                                 tools: AgentTools.specs(webSearch: true), dropMismatchedThinking: drop,
                                                 endpoint: endpoint)
            let text = body(request)
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
            for extra in ["\"fallbacks\"", "\"strict\"", "\"cache_control\"", "drop_block", "eager_input_streaming"] {
                #expect(!text.contains(extra), "\(extra) sent to \(endpoint.baseURL)")
            }
            #expect(text.contains("\"thinking\":\"hm\""), "thinking blocks are replayed as they came")
        }
    }

    @Test func deepSeekGoesToItsAnthropicBaseWithItsThinkingSettings() throws {
        let request = try ClaudeRequest.make(apiKey: key, model: deepSeekModel, system: "S", messages: threadWithThinking,
                                             tools: [], endpoint: .deepSeek)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/anthropic/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == key)
        let json = try JSONValue.parse(request.httpBody!)
        #expect(json["thinking"]?.serialized() == #"{"type":"enabled"}"#)
        #expect(json["output_config"]?.serialized() == #"{"effort":"high"}"#)
    }

    @Test func aCustomHostGetsNoThinkingOrEffortItMightNotKnow() throws {
        let request = try ClaudeRequest.make(apiKey: key, model: customModel, system: "S", messages: threadWithThinking,
                                             tools: [], endpoint: customEndpoint)
        #expect(request.url?.absoluteString == "http://192.168.1.20:4000/v1/messages")
        let json = try JSONValue.parse(request.httpBody!)
        #expect(json["thinking"] == nil)
        #expect(json["output_config"] == nil)
    }

    @Test func aKeylessCustomHostSendsNoKeyHeader() throws {
        let request = try ClaudeRequest.make(apiKey: "", model: customModel, system: "S", messages: threadWithThinking,
                                             tools: [], endpoint: customEndpoint)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test func deepSeekWithoutAKeyIsUnauthorizedWithoutARequest() async {
        let transport = FakeTransport([])
        let backend = ClaudeBackend(apiKey: "", model: deepSeekModel, endpoint: .deepSeek, transport: transport)
        await #expect(throws: AgentError.unauthorized) {
            try await backend.turn(system: "S", messages: threadWithThinking, tools: [], onDelta: { _ in })
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func otherHostsDontRetryASignatureShaped400() async {
        let transport = FakeTransport([
            FakeTransport.status(400, body: #"{"error":{"message":"Invalid `signature` in `thinking` block"}}"#),
            FakeTransport.status(200),
        ])
        let backend = ClaudeBackend(apiKey: key, model: deepSeekModel, endpoint: .deepSeek, transport: transport)
        await #expect(throws: AgentError.self) {
            try await backend.turn(system: "S", messages: threadWithThinking, tools: [], onDelta: { _ in })
        }
        #expect(transport.requests.count == 1)
    }

    @Test func theKeyGoesOnlyToTheEndpointsHost() async throws {
        let transport = FakeTransport([try endTurn()])
        let backend = ClaudeBackend(apiKey: key, model: customModel, endpoint: customEndpoint, transport: transport)
        _ = try await backend.turn(system: "S", messages: threadWithThinking, tools: [], onDelta: { _ in })
        #expect(transport.requests.map { $0.url?.host } == ["192.168.1.20"])
    }

    @Test func anthropicIsStillTheDefaultEndpoint() throws {
        let request = try ClaudeRequest.make(apiKey: key, model: .opus, system: "S", messages: threadWithThinking, tools: [])
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") != nil)
    }
}
