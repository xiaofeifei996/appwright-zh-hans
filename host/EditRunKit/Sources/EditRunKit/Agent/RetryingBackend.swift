import Foundation

/// Retries transient failures (rate limits, overload, network) with exponential backoff.
/// Sleep and randomness are injected so tests need no real waiting.
public struct RetryingBackend: AgentBackend {
    static let baseDelay = 1.0
    static let jitterFraction = 0.25
    /// A server-supplied `retry-after` is honoured, but never for longer than this.
    static let maxRetryAfter = 60.0
    /// Transient connection failures (see `AgentError.isTransientNetwork`) are retried for this long after the first
    /// one, so a request that lands in a dead spot or a suspended app has time to get a link back.
    static let networkBudget = 180.0
    static let maxNetworkBackoff = 15.0

    private let inner: any AgentBackend
    private let maxRetries: Int
    private let sleep: @Sendable (Double) async throws -> Void
    private let random: @Sendable () -> Double
    private let now: @Sendable () -> Date

    public init(inner: any AgentBackend, maxRetries: Int = 3,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
        self.inner = inner
        self.maxRetries = maxRetries
        self.sleep = sleep
        self.random = random
    }

    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        try await turn(system: system, messages: messages, tools: tools, dropMismatchedThinking: false, onDelta: onDelta)
    }

    public func turn(system: String, messages: [AgentMessage], tools: [ToolSpec], dropMismatchedThinking: Bool,
                     onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        var attempt = 0
        var networkFailingSince: Date?
        while true {
            do {
                try Task.checkCancellation()
                return try await inner.turn(system: system, messages: messages, tools: tools,
                                            dropMismatchedThinking: dropMismatchedThinking, onDelta: onDelta)
            } catch {
                let failure = Self.normalised(error)
                guard !Task.isCancelled else { throw failure }
                let delay: Double
                if let agentError = failure as? AgentError, agentError.isTransientNetwork {
                    let since = networkFailingSince ?? now()
                    networkFailingSince = since
                    let remaining = Self.networkBudget - now().timeIntervalSince(since)
                    guard remaining > 0 else { throw failure }
                    delay = min(backoff(attempt), Self.maxNetworkBackoff, remaining)
                } else {
                    guard attempt < maxRetries, let shortDelay = self.delay(after: failure, attempt: attempt) else { throw failure }
                    delay = shortDelay
                }
                onDelta(.reset)
                do { try await sleep(delay) } catch { throw AgentError.cancelled }
                attempt += 1
            }
        }
    }

    private func backoff(_ attempt: Int) -> Double {
        Self.baseDelay * pow(2, Double(min(attempt, 10))) * (1 + Self.jitterFraction * random())
    }

    private func delay(after error: any Error, attempt: Int) -> Double? {
        switch error as? AgentError {
        case .rateLimited(let retryAfter?): min(retryAfter, Self.maxRetryAfter)
        case .rateLimited(nil), .overloaded, .network: backoff(attempt)
        default: nil
        }
    }

    private static func normalised(_ error: any Error) -> any Error {
        error is CancellationError ? AgentError.cancelled : error
    }
}
