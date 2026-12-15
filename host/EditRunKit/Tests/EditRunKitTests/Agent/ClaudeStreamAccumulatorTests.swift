import Testing
import Foundation
@testable import EditRunKit

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "sse", subdirectory: "Fixtures/claude"))
    return try Data(contentsOf: url)
}

/// Feeds `data` to a parser in `chunkSize` pieces and applies every event to a fresh accumulator.
func replay(_ data: Data, chunkSize: Int = .max,
            onDelta: (AgentDelta) -> Void = { _ in }) throws -> AgentTurn {
    var parser = SSEParser()
    var acc = ClaudeStreamAccumulator()
    var offset = 0
    while offset < data.count {
        let end = chunkSize == .max ? data.count : min(offset + chunkSize, data.count)
        for event in parser.feed(data[offset..<end]) { try acc.apply(event, onDelta: onDelta) }
        offset = end
    }
    return try acc.finish()
}

private let thinkingJSON = #"{"type":"thinking","thinking":"I should write two files.\n","signature":"EqQBCkYIBxgCZZ=="}"#

@Suite struct ClaudeStreamAccumulatorTests {
    @Test func textEndTurn() throws {
        let turn = try replay(fixture("text_end_turn"))
        #expect(turn.content == [.text("Héllo ✓ wörld")])
        #expect(turn.stopReason == .endTurn)
        #expect(turn.servedModel == "claude-opus-5-5")
    }

    @Test func usageSumsMessageStartAndFinalOutputCount() throws {
        let turn = try replay(fixture("text_end_turn"))
        #expect(turn.usage == TokenUsage(input: 100, output: 12, cacheRead: 30, cacheWrite: 20))
    }

    @Test func thinkingAndTwoParallelToolUses() throws {
        let turn = try replay(fixture("thinking_two_parallel_tool_uses"))
        #expect(turn.stopReason == .toolUse)
        #expect(turn.usage == TokenUsage(input: 2000, output: 87, cacheRead: 1500, cacheWrite: 0))
        #expect(turn.content.count == 4)
        #expect(turn.content[0] == .opaque(try JSONValue.parse(thinkingJSON)))
        #expect(turn.content[1] == .text("Writing files."))
        let input = try JSONValue.parse(#"{"name":"App.swift","contents":"import SwiftUI\n"}"#)
        #expect(turn.content[2] == .toolUse(
            id: "toolu_01", name: "write_file", input: input,
            rawInput: #"{"name": "App.swift", "contents": "import SwiftUI\n"}"#))
        #expect(turn.content[3] == .toolUse(id: "toolu_02", name: "build", input: .object([]), rawInput: ""))
    }

    @Test func thinkingBlockKeepsMemberOrderAndRoundTripsThroughTheRequestEncoder() throws {
        let turn = try replay(fixture("thinking_two_parallel_tool_uses"))
        let messages = [AgentMessage(role: .user, content: [.text("go")]),
                        AgentMessage(role: .assistant, content: turn.content),
                        AgentMessage(role: .user, content: [.text("next")])]
        let request = try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "", messages: messages, tools: [])
        let body = try JSONValue.parse(try #require(request.httpBody))
        guard case .array(let msgs)? = body["messages"], case .array(let blocks)? = msgs[1]["content"] else {
            Issue.record("shape"); return
        }
        #expect(blocks[0].serialized() == thinkingJSON)
    }

    @Test func redactedThinkingIsCarriedVerbatim() throws {
        let raw = #"{"type":"redacted_thinking","data":"EmwKAhgB"}"#
        var acc = ClaudeStreamAccumulator()
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_start","message":{"model":"m","usage":{"input_tokens":1,"output_tokens":1}}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"content_block_start","index":0,"content_block":\#(raw)}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"content_block_stop","index":0}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_stop"}"#))
        #expect(try acc.finish().content == [.opaque(try JSONValue.parse(raw))])
    }

    @Test func truncatedToolJSONHasNilInputAndMaxTokens() throws {
        let turn = try replay(fixture("tool_input_truncated_max_tokens"))
        #expect(turn.stopReason == .maxTokens)
        #expect(turn.content == [.toolUse(id: "toolu_09", name: "write_file", input: nil,
                                          rawInput: #"{"name":"Big.swift","contents":"import Sw"#)])
    }

    @Test func refusalCarriesItsCategory() throws {
        let turn = try replay(fixture("refusal"))
        #expect(turn.stopReason == .refusal(category: "cyber"))
        #expect(turn.content.isEmpty)
    }

    @Test func pauseTurn() throws {
        let turn = try replay(fixture("pause_turn"))
        #expect(turn.stopReason == .pauseTurn)
        #expect(turn.content == [.text("Still working")])
    }

    @Test func midstreamOverloadedErrorThrowsOverloaded() throws {
        let data = try fixture("midstream_overloaded_error")
        #expect(throws: AgentError.overloaded) { try replay(data) }
    }

    @Test func otherErrorEventsThrowHTTPWithTheBody() throws {
        var acc = ClaudeStreamAccumulator()
        let body = #"{"type":"error","error":{"type":"api_error","message":"boom"}}"#
        #expect(throws: AgentError.http(status: 0, body: body)) {
            try acc.apply(SSEEvent(event: "error", data: body))
        }
    }

    @Test(arguments: ["text_end_turn", "thinking_two_parallel_tool_uses", "tool_input_truncated_max_tokens",
                      "refusal", "pause_turn"])
    func feedingOneByteAtATimeMatchesFeedingWhole(name: String) throws {
        let data = try fixture(name)
        #expect(try replay(data, chunkSize: 1) == replay(data))
    }

    @Test func unknownStopReasonsAreKept() throws {
        var acc = ClaudeStreamAccumulator()
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_start","message":{"model":"m","usage":{"input_tokens":1,"output_tokens":1}}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_delta","delta":{"stop_reason":"stop_sequence"},"usage":{"output_tokens":2}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_stop"}"#))
        #expect(try acc.finish().stopReason == .other("stop_sequence"))
    }

    @Test func aStreamThatEndsBeforeMessageStopIsAnError() throws {
        let whole = try fixture("text_end_turn")
        let cut = whole.prefix(whole.count / 2)
        #expect(throws: AgentError.self) { try replay(Data(cut)) }
    }

    @Test func emitsLiveDeltas() throws {
        let seen = Box<[AgentDelta]>([])
        _ = try replay(fixture("thinking_two_parallel_tool_uses"), onDelta: { d in seen.mutate { $0.append(d) } })
        #expect(seen.value.filter { if case .toolInput = $0 { false } else { true } }
                == [.thinking("I should write "), .thinking("two files.\n"), .text("Writing files."),
                    .toolStart(name: "write_file"), .toolStart(name: "build")])
    }

    @Test func aWriteFilesPartialInputStreamsPreviewsAndTheTurnIsUnchanged() throws {
        var parser = SSEParser()
        var acc = ClaudeStreamAccumulator(throttle: ToolInputThrottle(interval: 0, now: { Date(timeIntervalSince1970: 0) }))
        let seen = Box<[AgentDelta]>([])
        for event in parser.feed(try fixture("write_file_streaming_input")) {
            try acc.apply(event, onDelta: { d in seen.mutate { $0.append(d) } })
        }
        let previews = seen.value.compactMap { delta -> ToolInputPreview? in
            if case .toolInput(let preview) = delta { preview } else { nil }
        }
        #expect(previews.count >= 3)
        #expect(previews.allSatisfy { $0.tool == "write_file" && $0.index == 1 })
        #expect(previews.dropLast().allSatisfy { !$0.isFinal })
        let last = try #require(previews.last)
        #expect(last.isFinal)
        #expect(last.name == "Counter.swift")
        #expect(last.lineCount == 7)
        #expect(last.tailLines == ["    var body: some View {", #"        Button("\(n)") { n += 1 }"#, "    }", "}"])
        let turn = try acc.finish()
        guard case .toolUse(_, "write_file", let parsed, _)? = turn.content.last else { Issue.record("no tool use"); return }
        #expect(parsed?["name"]?.stringValue == "Counter.swift")
        #expect(parsed?["contents"]?.stringValue?.hasSuffix("    }\n}") == true)
    }

    @Test func otherToolsStreamNoPreviews() throws {
        let seen = Box<[AgentDelta]>([])
        _ = try replay(fixture("thinking_two_parallel_tool_uses"), onDelta: { d in seen.mutate { $0.append(d) } })
        let tools = seen.value.compactMap { delta -> String? in
            if case .toolInput(let p) = delta { p.tool } else { nil }
        }
        #expect(Set(tools) == ["write_file"])
    }

    @Test func contentForAnUnknownBlockIndexIsRejected() {
        var acc = ClaudeStreamAccumulator()
        #expect(throws: AgentError.self) {
            try acc.apply(SSEEvent(event: nil, data: #"{"type":"content_block_delta","index":3,"delta":{"type":"text_delta","text":"x"}}"#))
        }
    }

    @Test func toolInputNestedPastTheLimitBecomesNilInput() throws {
        let deep = String(repeating: "[", count: JSONValue.maxDepth + 5) + String(repeating: "]", count: JSONValue.maxDepth + 5)
        var acc = ClaudeStreamAccumulator()
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_start","message":{"model":"m","usage":{"input_tokens":1,"output_tokens":1}}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"build","input":{}}}"#))
        let delta = JSONValue.object(["type": .string("content_block_delta"), "index": .int(0), "delta": .object(
            ["type": .string("input_json_delta"), "partial_json": .string(deep)])])
        try acc.apply(SSEEvent(event: nil, data: delta.serialized()))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":2}}"#))
        try acc.apply(SSEEvent(event: nil, data: #"{"type":"message_stop"}"#))
        #expect(try acc.finish().content == [.toolUse(id: "t", name: "build", input: nil, rawInput: deep)])
    }
}
