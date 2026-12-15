import Testing
import Foundation
@testable import EditRunKit

/// Feeds an OpenAI-format SSE fixture through the parser and accumulator in `chunkSize`-byte pieces.
func replayOpenAI(_ data: Data, chunkSize: Int = .max, onDelta: (AgentDelta) -> Void = { _ in }) throws -> AgentTurn {
    var parser = SSEParser()
    var accumulator = OpenAIStreamAccumulator()
    var offset = 0
    while offset < data.count {
        let end = min(offset + chunkSize, data.count)
        for event in parser.feed(data[offset..<end]) { try accumulator.apply(event, onDelta: onDelta) }
        offset = end
    }
    return try accumulator.finish()
}

private func sse(_ chunks: [String]) -> Data {
    Data((chunks.map { "data: \($0)\n\n" } + ["data: [DONE]\n\n"]).joined().utf8)
}

private func finishing(_ reason: String) -> Data {
    sse([#"{"model":"m","choices":[{"index":0,"delta":{"content":"x"},"finish_reason":null}]}"#,
         #"{"model":"m","choices":[{"index":0,"delta":{},"finish_reason":"\#(reason)"}]}"#,
         #"{"model":"m","choices":[],"usage":{"prompt_tokens":1,"completion_tokens":1}}"#])
}

@Suite struct OpenAIStreamAccumulatorTests {
    @Test func aToolCallSplitAcrossFiveChunksIsReassembled() throws {
        let data = try ProviderFixtures.data("openai-tool-call-split.sse")
        for size in [7, 64, Int.max] {
            let turn = try replayOpenAI(data, chunkSize: size)
            #expect(turn.stopReason == .toolUse)
            #expect(turn.servedModel == "gpt-5.5-2026-04-23")
            #expect(turn.content.count == 2)
            #expect(turn.content.first == .text("Writing the view."))
            guard case .toolUse(let id, let name, let input, _) = turn.content.last else { Issue.record("no call"); return }
            #expect(id == "call_abc")
            #expect(name == "write_file")
            #expect(input?["name"]?.stringValue == "ContentView.swift")
            #expect(input?["contents"]?.stringValue == "Text(\"hi\")")
        }
    }

    @Test func liveDeltasCarryTextTheToolStartAndInputPreviews() throws {
        var deltas: [AgentDelta] = []
        _ = try replayOpenAI(try ProviderFixtures.data("openai-tool-call-split.sse")) { deltas.append($0) }
        #expect(deltas.prefix(2) == [.text("Writing "), .text("the view.")])
        #expect(deltas.contains(.toolStart(name: "write_file")))
        #expect(deltas.contains { if case .toolInput = $0 { true } else { false } })
    }

    @Test func interleavedParallelCallsStayApartInIndexOrder() throws {
        let turn = try replayOpenAI(try ProviderFixtures.data("openai-parallel-calls.sse"))
        let calls = turn.content.compactMap { block -> (String, String?)? in
            if case .toolUse(let id, _, let input, _) = block { (id, input?["name"]?.stringValue) } else { nil }
        }
        #expect(calls.map(\.0) == ["call_1", "call_2"])
        #expect(calls.map(\.1) == ["A.swift", "B.swift"])
    }

    @Test func cachedPromptTokensCountAsCacheReads() throws {
        let turn = try replayOpenAI(try ProviderFixtures.data("openai-tool-call-split.sse"))
        #expect(turn.usage == TokenUsage(input: 400, output: 50, cacheRead: 600))
        #expect(!turn.usageMissing)
    }

    @Test func aCallCutOffByLengthHasNoInputAndNoUsageMeansUnpriced() throws {
        let turn = try replayOpenAI(try ProviderFixtures.data("openai-length-cutoff.sse"))
        #expect(turn.stopReason == .maxTokens)
        guard case .toolUse(_, "write_file", let input, let raw) = turn.content.last else { Issue.record("no call"); return }
        #expect(input == nil)
        #expect(raw.hasPrefix(#"{"name":"A.swift""#))
        #expect(turn.usageMissing)
        #expect(turn.usage == TokenUsage())
        #expect(turn.servedModel == "llama3.1:8b")
    }

    @Test(arguments: [("stop", StopReason.endTurn), ("tool_calls", .toolUse), ("length", .maxTokens),
                      ("content_filter", .refusal(category: "content_filter")), ("weird", .other("weird"))])
    func finishReasonsMapToStopReasons(reason: String, expected: StopReason) throws {
        #expect(try replayOpenAI(finishing(reason)).stopReason == expected)
    }

    @Test func reasoningIsShownLiveButNotKept() throws {
        var deltas: [AgentDelta] = []
        let turn = try replayOpenAI(try ProviderFixtures.data("openai-reasoning-text.sse")) { deltas.append($0) }
        #expect(deltas.first == .thinking("Let me think."))
        #expect(turn.content == [.text("Done.")])
        #expect(turn.stopReason == .endTurn)
    }

    @Test func aCallWithoutAnIDGetsAStableOne() throws {
        let data = sse([
            #"{"model":"m","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"name":"build","arguments":"{}"}}]},"finish_reason":null}]}"#,
            #"{"model":"m","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
        ])
        let first = try replayOpenAI(data), second = try replayOpenAI(data)
        guard case .toolUse(let id, "build", _, _) = first.content.first else { Issue.record("no call"); return }
        #expect(!id.isEmpty)
        #expect(first == second)
    }

    @Test func aStreamThatEndsWithoutAFinishReasonFails() {
        let data = Data((#"data: {"model":"m","choices":[{"index":0,"delta":{"content":"x"},"finish_reason":null}]}"# + "\n\n").utf8)
        #expect(throws: AgentError.self) { try replayOpenAI(data) }
    }

    @Test func anErrorEventSurfacesAsAnHTTPError() {
        let data = sse([#"{"error":{"message":"upstream failed","code":502}}"#])
        #expect(throws: AgentError.self) { try replayOpenAI(data) }
    }
}
