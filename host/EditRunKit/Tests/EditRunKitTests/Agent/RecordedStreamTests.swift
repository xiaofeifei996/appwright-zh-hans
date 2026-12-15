import Testing
import Foundation
@testable import EditRunKit

/// Real `/v1/messages` streams from the Stage 4 live smoke (`claude-haiku-5-5`, prompt "a tip calculator", sent
/// with `thinking: {type: adaptive, display: summarized}`), recorded verbatim by `-agent-record-sse`. They are
/// three consecutive turns of one run: write two files, build, then end the turn.
///
/// Shapes worth knowing, all present in these streams and all ignored or handled by the accumulator:
/// - `ping` events, and trailing spaces padding some `data:` lines.
/// - Extra fields: `container`, `diagnostics`, `service_tier`, `inference_geo`, `speed`, `caller` on tool_use,
///   `output_tokens_details.thinking_tokens` and `iterations` in usage. Thinking tokens are already inside `output_tokens`.
/// - A summarized thinking block streams `thinking_delta`s, then one long `signature_delta`.
/// - `usage` in `message_start` carries the input and cache counts, and `message_delta` repeats them with the final
///   `output_tokens`. The prompt cache covers only the system prompt and tools (1159 tokens): the write is in turn 1,
///   the reads in turns 2 and 3, while the growing conversation is billed as plain input.
/// - `stop_details` is `null` in `message_start` and in `message_delta.delta` on every normal stop. A non-null
///   value (expected on a refusal, under `delta.stop_details`) has NOT been observed yet: still unconfirmed.
@Suite struct RecordedStreamTests {
    private static let servedModel = "claude-haiku-5-5"

    @Test func turn1ThinksThenWritesTwoFiles() throws {
        let turn = try replay(fixture("recorded_haiku_turn1"))
        #expect(turn.stopReason == .toolUse)
        #expect(turn.servedModel == Self.servedModel)
        #expect(turn.usage == TokenUsage(input: 116, output: 3575, cacheRead: 0, cacheWrite: 1159))

        guard case .opaque(let thinking) = try #require(turn.content.first) else {
            Issue.record("first block is not the thinking block"); return
        }
        #expect(thinking["type"] == .string("thinking"))
        #expect(thinking["signature"] != .string(""))
        if case .string(let text)? = thinking["thinking"] { #expect(text.hasPrefix("I'm weighing")) }
        else { Issue.record("thinking text missing") }

        let writes = try toolCalls(turn)
        #expect(writes.map(\.name) == ["write_file", "write_file"])
        #expect(writes.map { $0.input?["name"] } == [.string("App.swift"), .string("ContentView.swift")])
        for write in writes {
            guard case .string(let contents)? = write.input?["contents"] else { Issue.record("no contents"); continue }
            #expect(contents.contains("import SwiftUI"))
        }
    }

    @Test func turn2BuildsWithEmptyInput() throws {
        let turn = try replay(fixture("recorded_haiku_turn2"))
        #expect(turn.stopReason == .toolUse)
        #expect(turn.usage == TokenUsage(input: 3781, output: 24, cacheRead: 1159, cacheWrite: 0))
        let calls = try toolCalls(turn)
        #expect(calls.map(\.name) == ["build"])
        #expect(calls.first?.input == .object([JSONValue.Member]()))
    }

    @Test func turn3EndsWithText() throws {
        let turn = try replay(fixture("recorded_haiku_turn3"))
        #expect(turn.stopReason == .endTurn)
        #expect(turn.usage == TokenUsage(input: 3817, output: 81, cacheRead: 1159, cacheWrite: 0))
        guard case .text(let text)? = turn.content.first, turn.content.count == 1 else {
            Issue.record("expected a single text block"); return
        }
        #expect(text.hasPrefix("The tip calculator is built and compiles"))
    }

    @Test(arguments: ["recorded_haiku_turn1", "recorded_haiku_turn2", "recorded_haiku_turn3"])
    func tinyChunksDecodeTheSameTurn(name: String) throws {
        let data = try fixture(name)
        #expect(try replay(data, chunkSize: 7) == replay(data))
    }

    @Test func accumulatedUsageMatchesTheRunRecord() throws {
        let total = try ["recorded_haiku_turn1", "recorded_haiku_turn2", "recorded_haiku_turn3"]
            .map { try replay(fixture($0)).usage }.reduce(TokenUsage(), +)
        // The agent.json of the same run: input 7714, output 3680, cacheRead 2318, cacheWrite 1159.
        #expect(total == TokenUsage(input: 7714, output: 3680, cacheRead: 2318, cacheWrite: 1159))
    }

    private func toolCalls(_ turn: AgentTurn) throws -> [(name: String, input: JSONValue?)] {
        turn.content.compactMap { block in
            if case .toolUse(_, let name, let input, _) = block { return (name, input) }
            return nil
        }
    }
}
