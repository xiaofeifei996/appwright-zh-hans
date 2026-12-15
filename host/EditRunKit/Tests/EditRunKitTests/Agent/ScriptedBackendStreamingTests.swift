import Testing
import Foundation
@testable import EditRunKit

private func writeTurn(_ name: String, _ contents: String) -> AgentTurn {
    let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
    return AgentTurn(content: [.text("Writing."), .toolUse(id: "w1", name: "write_file", input: input, rawInput: input.serialized()),
                               .toolUse(id: "b1", name: "build", input: .object([JSONValue.Member]()), rawInput: "{}")],
                     stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5")
}

private final class Deltas: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [AgentDelta] = []
    func add(_ d: AgentDelta) { lock.withLock { all.append(d) } }
    var value: [AgentDelta] { lock.withLock { all } }
}

@Suite struct ScriptedBackendStreamingTests {
    private let contents = (1...30).map { "let line\($0) = \($0)" }.joined(separator: "\n")

    private func run(streams: Bool) async throws -> [AgentDelta] {
        let backend = ScriptedBackend([.turn(writeTurn("A.swift", contents))], streamsToolInput: streams, chunkDelay: .zero)
        let seen = Deltas()
        _ = try await backend.turn(system: "", messages: [], tools: [], onDelta: { seen.add($0) })
        return seen.value
    }

    @Test func withTheFlagOnAWriteStreamsGrowingPreviewsEndingFinal() async throws {
        let deltas = try await run(streams: true)
        let previews = deltas.compactMap { d -> ToolInputPreview? in if case .toolInput(let p) = d { p } else { nil } }
        #expect(previews.count > 2)
        #expect(previews.allSatisfy { $0.tool == "write_file" })
        #expect(zip(previews, previews.dropFirst()).allSatisfy { $0.lineCount <= $1.lineCount })
        let last = try #require(previews.last)
        #expect(last.isFinal && last.name == "A.swift" && last.lineCount == 30)
        #expect(deltas.contains(.toolStart(name: "write_file")))
    }

    @Test func otherToolsStreamNothingAndTheFlagOffStreamsNoPreviews() async throws {
        _ = try await run(streams: true)
        let off = try await run(streams: false)
        #expect(!off.contains { if case .toolInput = $0 { true } else { false } })
        #expect(off == [.text("Writing.")])
    }

    @Test func theTurnItselfIsUnchanged() async throws {
        let backend = ScriptedBackend([.turn(writeTurn("A.swift", contents))], streamsToolInput: true, chunkDelay: .zero)
        let turn = try await backend.turn(system: "", messages: [], tools: [], onDelta: { _ in })
        #expect(turn == writeTurn("A.swift", contents))
    }
}
