import EditRunKit
import Foundation

/// The real backend for a model: `AgentBackendFactory` over a session that never follows redirects (a redirect must
/// never carry a key to another host), with the custom endpoint read when each request starts.
enum LiveBackends {
    static let transport = URLSessionTransport(session: URLSessionTransport.makeNonRedirectingSession())

    static func make(key: String, model: AgentModel, custom: CustomEndpointStore = .live) -> any AgentBackend {
        do {
            return try AgentBackendFactory.make(model: model, keys: { $0 == model.provider ? key : nil },
                                                custom: custom.load(), transport: transport)
        } catch {
            return FailingBackend(error: error.agentError)
        }
    }
}

/// A backend that fails every turn the same way: a model the factory couldn't serve still gets the usual error path.
struct FailingBackend: AgentBackend {
    let error: AgentError
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn { throw error }
}

private extension AgentBackendFactory.Failure {
    /// A missing key reads as missing, not as one the provider rejected.
    var agentError: AgentError {
        switch self {
        case .missingKey: .missingKey
        case .noCustomEndpoint: .invalidResponse("No custom endpoint is set up. Add one in Settings → Providers.")
        case .invalidEndpoint: .invalidResponse("The custom endpoint's URL isn't allowed. Fix it in Settings → Providers.")
        }
    }
}
