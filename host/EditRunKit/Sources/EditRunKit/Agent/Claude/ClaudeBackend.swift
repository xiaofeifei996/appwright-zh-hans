import Foundation

/// `AgentBackend` for the Anthropic Messages API. Maps HTTP and stream failures to `AgentError` and
/// scrubs the API key from everything it throws or returns. Its descriptions and mirror leave the key out too.
public struct ClaudeBackend: AgentBackend, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let apiKey: String
    private let model: AgentModel
    private let endpoint: ClaudeEndpoint
    private let transport: any HTTPTransport

    public init(apiKey: String, model: AgentModel, endpoint: ClaudeEndpoint = .anthropic,
                transport: any HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.model = model
        self.endpoint = endpoint
        self.transport = transport
    }

    public var description: String { "ClaudeBackend(model: \(model.id), apiKey: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["model": model.id, "apiKey": "<redacted>"], displayStyle: .struct) }

    /// A signature rejection (the thread's prefix no longer matches the one its thinking blocks were signed against) is
    /// retried once with the API told to drop the blocks it can't verify; the turn then reports the drop.
    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        try await turn(system: system, messages: messages, tools: tools, dropMismatchedThinking: false, onDelta: onDelta)
    }

    /// With `dropMismatchedThinking` the first try already carries drop_block, so a thread that needed it once doesn't
    /// pay a rejected request on every turn. Only Anthropic signs thinking against the prefix: other hosts get neither
    /// drop_block nor the retry.
    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec], dropMismatchedThinking: Bool,
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        guard endpoint.isAnthropic else {
            return try await attempt(system: system, messages: messages, tools: tools, dropping: false, onDelta: onDelta)
        }
        do {
            return try await attempt(system: system, messages: messages, tools: tools,
                                     dropping: dropMismatchedThinking && messages.containsThinking, onDelta: onDelta)
        } catch let error as AgentError where error.isThinkingSignatureRejection && messages.containsThinking {
            return try await attempt(system: system, messages: messages, tools: tools, dropping: true, onDelta: onDelta)
        }
    }

    private func attempt(system: String, messages: [AgentMessage], tools: [ToolSpec], dropping: Bool,
                         onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        do {
            let request: URLRequest
            do {
                request = try ClaudeRequest.make(apiKey: apiKey, model: model, system: system, messages: messages,
                                                 tools: tools, dropMismatchedThinking: dropping, endpoint: endpoint)
            } catch AgentError.invalidResponse("malformed API key") { throw AgentError.unauthorized }
            let (response, stream) = try await transport.send(request)
            guard response.statusCode == 200 else { throw await failure(for: response, body: stream) }

            var parser = SSEParser()
            var accumulator = ClaudeStreamAccumulator()
            for try await chunk in stream {
                for event in parser.feed(chunk) { try accumulator.apply(event, onDelta: onDelta) }
            }
            try Task.checkCancellation()
            let turn = try accumulator.finish()
            guard dropping else { return turn }
            // Only these two values are read from the response; headers as a whole are never logged (the key is in ours).
            return turn.recordingThinkingDrop(ThinkingDrop(
                prefixMismatch: response.value(forHTTPHeaderField: "anthropic-thinking-prefix-mismatch").map(scrub),
                inputTransformations: (accumulator.inputTransformations
                                       ?? response.value(forHTTPHeaderField: "input_transformations")).map(scrub)))
        } catch {
            throw mapped(error)
        }
    }

    private var failures: BackendFailures {
        BackendFailures(apiKey: apiKey, unauthorizedStatuses: [401], overloadedStatuses: [529])
    }

    private func failure(for response: HTTPURLResponse, body: AsyncThrowingStream<Data, Error>) async -> AgentError {
        await failures.failure(for: response, body: body)
    }

    private func mapped(_ error: any Error) -> AgentError { failures.mapped(error) }
    private func scrub(_ text: String) -> String { failures.scrub(text) }
}
