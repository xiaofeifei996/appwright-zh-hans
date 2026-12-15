import Foundation

/// `AgentBackend` for OpenAI Chat Completions (OpenAI, OpenRouter and OpenAI-format servers). Maps HTTP and stream
/// failures to `AgentError` and scrubs the API key from everything it throws; its descriptions leave the key out.
/// Statuses per https://developers.openai.com/api/docs/guides/error-codes (checked 2026-12-08): 401 bad key, 403
/// unsupported region or revoked access, 429 rate limit or quota, 500/503 server errors (503 overloaded). OpenRouter
/// adds 402 (no credits, passed through) and 502 (upstream model down,
/// https://openrouter.ai/docs/api/reference/errors-and-debugging, checked 2026-12-08).
public struct OpenAIChatBackend: AgentBackend, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let apiKey: String
    private let model: AgentModel
    private let endpoint: OpenAIEndpoint
    private let transport: any HTTPTransport

    public init(apiKey: String, model: AgentModel, endpoint: OpenAIEndpoint,
                transport: any HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.model = model
        self.endpoint = endpoint
        self.transport = transport
    }

    public var description: String { "OpenAIChatBackend(model: \(model.id), apiKey: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["model": model.id, "apiKey": "<redacted>"], displayStyle: .struct) }

    private var failures: BackendFailures {
        BackendFailures(apiKey: apiKey, unauthorizedStatuses: [401, 403], overloadedStatuses: [502, 503, 529])
    }

    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        do {
            let request: URLRequest
            do {
                request = try OpenAIChatRequest.make(endpoint: endpoint, apiKey: apiKey, model: model, system: system,
                                                     messages: messages, tools: tools)
            } catch AgentError.invalidResponse("malformed API key") { throw AgentError.unauthorized }
            let (response, stream) = try await transport.send(request)
            guard response.statusCode == 200 else { throw await failures.failure(for: response, body: stream) }

            var parser = SSEParser()
            var accumulator = OpenAIStreamAccumulator()
            for try await chunk in stream {
                for event in parser.feed(chunk) { try accumulator.apply(event, onDelta: onDelta) }
            }
            try Task.checkCancellation()
            return try accumulator.finish()
        } catch {
            throw failures.mapped(error)
        }
    }
}
