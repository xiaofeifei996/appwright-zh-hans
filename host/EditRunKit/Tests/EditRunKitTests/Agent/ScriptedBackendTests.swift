import Testing
import Foundation
@testable import EditRunKit

private func turn(_ text: String) -> AgentTurn {
    AgentTurn(content: [.text(text)], stopReason: .endTurn,
              usage: TokenUsage(input: 1, output: 2, cacheRead: 3, cacheWrite: 4), servedModel: "m")
}

@Suite struct ScriptedBackendTests {
    @Test func returnsScriptedTurnsInOrderThenThrowsWhenExhausted() async throws {
        let backend = ScriptedBackend([.turn(turn("a")), .turn(turn("b"))])
        let first = try await backend.turn(system: "s", messages: [], tools: [], onDelta: { _ in })
        let second = try await backend.turn(system: "s", messages: [], tools: [], onDelta: { _ in })
        #expect(first.content == [.text("a")])
        #expect(second.content == [.text("b")])
        await #expect(throws: ScriptedBackend.Exhausted.self) {
            try await backend.turn(system: "s", messages: [], tools: [], onDelta: { _ in })
        }
    }

    @Test func scriptedErrorsAreThrown() async {
        let backend = ScriptedBackend([.failure(AgentError.overloaded)])
        await #expect(throws: AgentError.overloaded) {
            try await backend.turn(system: "s", messages: [], tools: [], onDelta: { _ in })
        }
    }

    @Test func recordsEveryRequest() async throws {
        let backend = ScriptedBackend([.turn(turn("a"))])
        let msg = AgentMessage(role: .user, content: [.text("hi")])
        let tool = ToolSpec(name: "t", description: "d", inputSchema: .object([]))
        _ = try await backend.turn(system: "sys", messages: [msg], tools: [tool], onDelta: { _ in })
        let requests = backend.requests
        #expect(requests.count == 1)
        #expect(requests[0].system == "sys")
        #expect(requests[0].messages == [msg])
        #expect(requests[0].tools == [tool])
    }

    @Test func emitsTextDeltasForScriptedText() async throws {
        let backend = ScriptedBackend([.turn(turn("hello"))])
        let seen = Box<[AgentDelta]>([])
        _ = try await backend.turn(system: "", messages: [], tools: [], onDelta: { d in seen.mutate { $0.append(d) } })
        #expect(seen.value == [.text("hello")])
    }

    @Test func usageAddsComponentwise() {
        let a = TokenUsage(input: 1, output: 2, cacheRead: 3, cacheWrite: 4)
        #expect(a + a == TokenUsage(input: 2, output: 4, cacheRead: 6, cacheWrite: 8))
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return _value }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); defer { lock.unlock() }; f(&_value) }
}
