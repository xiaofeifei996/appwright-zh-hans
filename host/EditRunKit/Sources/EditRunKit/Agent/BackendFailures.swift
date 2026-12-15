import Foundation

/// Maps a provider's HTTP and stream failures to `AgentError` and scrubs the API key from everything it returns.
/// Shared by the Claude-format and OpenAI-format backends; only which statuses mean what differs.
struct BackendFailures: Sendable {
    static let maxErrorBodyBytes = 64 * 1024

    let apiKey: String
    let unauthorizedStatuses: Set<Int>
    let overloadedStatuses: Set<Int>

    func failure(for response: HTTPURLResponse, body: AsyncThrowingStream<Data, Error>) async -> AgentError {
        let status = response.statusCode
        if unauthorizedStatuses.contains(status) { return .unauthorized }
        if status == 429 { return .rateLimited(retryAfter: Self.retryAfter(response)) }
        if overloadedStatuses.contains(status) { return .overloaded }
        // Reads a key's length past the limit and scrubs before cutting, so a key that straddles the cut is still
        // found whole and can't leave its prefix behind.
        let raw = await Self.readBody(body, limit: Self.maxErrorBodyBytes + apiKey.utf8.count)
        let scrubbed = scrub(String(decoding: raw, as: UTF8.self))
        return .http(status: status, body: String(decoding: scrubbed.utf8.prefix(Self.maxErrorBodyBytes), as: UTF8.self))
    }

    func mapped(_ error: any Error) -> AgentError {
        switch error {
        case let e as AgentError: return scrub(e)
        case is CancellationError: return .cancelled
        case let e as URLError where e.code == .cancelled: return .cancelled
        case let e as URLError:
            return .network(scrub("\(e.localizedDescription) (URLError \(e.code.rawValue))"), code: e.code.rawValue)
        default: return .network(scrub(error.localizedDescription))
        }
    }

    func scrub(_ error: AgentError) -> AgentError {
        switch error {
        case .network(let m, let code): .network(scrub(m), code: code)
        case .http(let status, let body): .http(status: status, body: scrub(body))
        case .invalidResponse(let m): .invalidResponse(scrub(m))
        case .unauthorized, .missingKey, .rateLimited, .overloaded, .cancelled: error
        }
    }

    /// Removes the key (raw and whitespace-trimmed) from text that may have come from the server.
    func scrub(_ text: String) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return [apiKey, trimmed].filter { !$0.isEmpty }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "<redacted>") }
    }

    private static func retryAfter(_ response: HTTPURLResponse) -> Double? {
        guard let text = response.value(forHTTPHeaderField: "retry-after"), let seconds = Double(text),
              seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func readBody(_ stream: AsyncThrowingStream<Data, Error>, limit: Int) async -> Data {
        var body = Data()
        do {
            for try await chunk in stream {
                body.append(chunk)
                if body.count >= limit { break }
            }
        } catch {}
        return body.prefix(limit)
    }
}
