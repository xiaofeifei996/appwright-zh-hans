import Foundation
import SwiftSoup

public struct WebSearchHit: Equatable, Sendable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) { self.title = title; self.url = url; self.snippet = snippet }
}

public enum WebSearchResult: Equatable, Sendable {
    case results([WebSearchHit])
    /// Text for the model: what went wrong and what the user can do about it.
    case error(String)
}

public protocol WebSearching: Sendable {
    func search(_ query: String) async throws -> WebSearchResult
}

public enum WebSearchFormatter {
    public static func text(query: String, hits: [WebSearchHit]) -> String {
        guard !hits.isEmpty else { return "No web results for “\(query)”. Try different words." }
        var lines = ["Web results for “\(query)”:"]
        for (offset, hit) in hits.enumerated() {
            lines += ["\(offset + 1). \(hit.title)", "   \(hit.url)", "   \(hit.snippet)"]
        }
        return lines.joined(separator: "\n")
    }
}

/// Brave Search API client. The key comes from a closure read on every call and is never stored, logged, described or
/// echoed in an error. Every failure becomes text for the model; only cancellation is rethrown.
public struct BraveSearchClient: WebSearching, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static let endpoint = "https://api.search.brave.com/res/v1/web/search"
    public static let resultCount = 5
    static let maxQueryCharacters = 400
    static let maxBodyBytes = 512 * 1024
    static let maxErrorBodyBytes = 16 * 1024
    static let maxSnippetCharacters = 200
    static let maxTitleCharacters = 150
    static let tokenHeader = "X-Subscription-Token"
    private static let settingsHint = "Settings → Agent → Web search"
    static let noKeyMessage = "Web search isn't set up: there is no Brave Search key. The user can add one in \(settingsHint)."

    private let transport: any HTTPTransport
    private let key: @Sendable () -> String?

    public init(transport: any HTTPTransport, key: @escaping @Sendable () -> String?) {
        self.transport = transport; self.key = key
    }

    public var description: String { "BraveSearchClient(key: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["key": "<redacted>"], displayStyle: .struct) }

    /// A log-safe description: method, URL, header names and no token.
    public static func redactedDescription(_ request: URLRequest) -> String {
        let headers = (request.allHTTPHeaderFields ?? [:]).keys.sorted().map { name in
            name.lowercased() == tokenHeader.lowercased() ? "\(name): <redacted>" : name
        }
        return "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "?") headers=[\(headers.joined(separator: ", "))]"
    }

    public func search(_ rawQuery: String) async throws -> WebSearchResult {
        let query = String(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxQueryCharacters))
        guard !query.isEmpty else { return .error("Web search needs a non-empty query.") }
        guard let token = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            return .error(Self.noKeyMessage)
        }
        guard Self.isWellFormed(token) else { return .error(Self.invalidKey) }

        do {
            let (response, stream) = try await transport.send(Self.makeRequest(query: query, token: token))
            guard response.statusCode == 200 else { return await failure(status: response.statusCode, body: stream) }
            guard let body = try await Self.collect(stream, limit: Self.maxBodyBytes) else {
                return .error("Web search failed: the response was too large.")
            }
            guard let hits = Self.parse(body) else { return .error("Web search failed: the response was unreadable.") }
            return .results(hits)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            return .error("Web search failed: couldn't reach Brave Search (offline or timed out).")
        }
    }

    // MARK: Request

    private static let invalidKey = "Web search failed: the Brave Search key was rejected (invalid). The user can fix it in \(settingsHint)."

    static func makeRequest(query: String, token: String) -> URLRequest {
        var components = URLComponents(string: endpoint)!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: String(resultCount)),
            URLQueryItem(name: "text_decorations", value: "false"),
            URLQueryItem(name: "extra_snippets", value: "false"),
        ]
        var request = URLRequest(url: components.url!)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: tokenHeader)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Visible ASCII only, so no stray whitespace or control character reaches a header value.
    static func isWellFormed(_ token: String) -> Bool {
        token.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }

    // MARK: Response

    private func failure(status: Int, body: AsyncThrowingStream<Data, Error>) async -> WebSearchResult {
        switch status {
        case 401, 403, 422: return .error(Self.invalidKey)
        case 404: return .error("Web search failed: Brave says this key has no active search plan. The user can check it in \(Self.settingsHint).")
        case 429:
            let data = (try? await Self.collect(body, limit: Self.maxErrorBodyBytes)) ?? nil
            let code = data.flatMap(Self.errorCode)
            if code == "QUOTA_LIMITED" { return .error("Web search failed: the Brave Search plan is over its quota. Don't search again this request.") }
            return .error("Web search failed: Brave's rate limit was hit. Wait a moment before searching again.")
        default: return .error("Web search failed: Brave Search answered HTTP \(status).")
        }
    }

    /// The body, or nil when it passes `limit` bytes.
    static func collect(_ stream: AsyncThrowingStream<Data, Error>, limit: Int) async throws -> Data? {
        var data = Data()
        for try await chunk in stream {
            data.append(chunk)
            if data.count > limit { return nil }
        }
        return data
    }

    private static func errorCode(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return nil }
        return error["code"] as? String
    }

    private struct Payload: Decodable {
        struct Web: Decodable {
            struct Result: Decodable { let title: String?; let url: String?; let description: String? }
            let results: [Result]?
        }
        let web: Web?
    }

    static func parse(_ data: Data) -> [WebSearchHit]? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        return (payload.web?.results ?? []).compactMap { result in
            guard let raw = result.url, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            let title = plainText(result.title ?? "", limit: maxTitleCharacters)
            return WebSearchHit(title: title.isEmpty ? url.host ?? raw : title, url: raw,
                                snippet: plainText(result.description ?? "", limit: maxSnippetCharacters))
        }
    }

    /// Tags stripped, entities decoded, whitespace collapsed, cut to `limit` characters with an ellipsis.
    static func plainText(_ html: String, limit: Int) -> String {
        let text = (try? SwiftSoup.parseBodyFragment(html).text()) ?? html
        let collapsed = PageMarkdownRenderer.collapse(text)
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
