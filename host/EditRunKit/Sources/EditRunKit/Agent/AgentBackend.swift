import Foundation

public protocol AgentBackend: Sendable {
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn

    /// With `dropMismatchedThinking`, the request tells the API to drop thinking blocks it can't verify against the
    /// conversation prefix instead of rejecting it (a thread that already needed that once). Backends that don't
    /// talk to such an API ignore it.
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec], dropMismatchedThinking: Bool,
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn
}

extension AgentBackend {
    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec], dropMismatchedThinking: Bool,
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        try await turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}
