import Foundation

public enum ModelListResult: Equatable, Sendable {
    case list([ModelListEntry])
    /// 401 or 403: the key was rejected.
    case invalid
    /// Anything else, with the key scrubbed from the message.
    case error(String)
}

/// Fetches a provider's model list. This is also the key check: a list means the key works.
public struct ModelListClient: Sendable {
    static let anthropicVersion = "2023-06-01"
    /// Anthropic pages at up to 1,000 models; this only stops a server that never says it's done.
    static let maxPages = 10
    static let maxBodyBytes = 16 * 1024 * 1024

    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) { self.transport = transport }

    public func fetch(_ endpoint: ProviderEndpoint, key: String) async -> ModelListResult {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A key that can't be a header value is never sent. Empty is fine: local servers often need none.
        guard key.isEmpty || ClaudeRequest.isWellFormed(key) else { return .invalid }
        do {
            var entries: [ModelListEntry] = []
            var cursor: String?
            for _ in 0..<Self.maxPages {
                let (status, body) = try await get(Self.request(endpoint, key: key, after: cursor))
                switch status {
                case 200: break
                case 401, 403: return .invalid
                default: return .error("HTTP \(status): \(Self.scrubbedPrefix(body, key: key))")
                }
                switch endpoint.shape {
                case .anthropic:
                    let page = try ModelListParser.anthropic(body)
                    entries += page.entries
                    cursor = page.nextCursor
                case .idsOnly:
                    let ids = try ModelListParser.idsOnly(body)
                    entries = endpoint.provider == .openai ? ModelListParser.chatModels(ids) : ids
                case .openRouter:
                    entries = try ModelListParser.openRouter(body)
                }
                if cursor == nil { break }
            }
            return .list(entries)
        } catch is DecodingError {
            return .error("The server's model list wasn't in the expected format.")
        } catch {
            return .error(Self.scrub(error.localizedDescription, key: key))
        }
    }

    /// Built from the endpoint's own URL only, so the key can't reach another host.
    static func request(_ endpoint: ProviderEndpoint, key: String, after cursor: String?) -> URLRequest {
        var url = endpoint.listURL
        if let cursor { url.append(queryItems: [URLQueryItem(name: "after_id", value: cursor)]) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        switch endpoint.auth {
        case .xAPIKey:
            request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        case .bearer:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        return request
    }

    private func get(_ request: URLRequest) async throws -> (Int, Data) {
        let (response, stream) = try await transport.send(request)
        var body = Data()
        for try await chunk in stream {
            body.append(chunk)
            if body.count > Self.maxBodyBytes { throw AgentError.invalidResponse("model list too large") }
        }
        return (response.statusCode, body)
    }

    /// The most of an error body kept in a message.
    static let maxErrorBodyBytes = 2048

    /// Scrubs the whole body before cutting it, so a key that straddles the cut can't leave its prefix behind.
    static func scrubbedPrefix(_ body: Data, key: String) -> String {
        let scrubbed = scrub(String(decoding: body, as: UTF8.self), key: key)
        return String(decoding: scrubbed.utf8.prefix(maxErrorBodyBytes), as: UTF8.self)
    }

    static func scrub(_ text: String, key: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: "<redacted>")
    }
}

/// Settings → Test for one provider: the key works when its model list loads.
public struct ModelListKeyChecker: KeyChecking {
    private let client: ModelListClient
    private let endpoint: ProviderEndpoint
    private let key: String

    public init(client: ModelListClient, endpoint: ProviderEndpoint, key: String) {
        self.client = client; self.endpoint = endpoint; self.key = key
    }

    public func checkKey() async -> KeyCheck {
        switch await client.fetch(endpoint, key: key) {
        case .list: .valid
        case .invalid: .invalid
        case .error(let message): .error(message)
        }
    }
}
