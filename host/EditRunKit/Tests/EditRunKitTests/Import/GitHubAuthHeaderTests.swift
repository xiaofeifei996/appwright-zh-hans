import Testing
import Foundation
@testable import EditRunKit

@Suite(.serialized) struct GitHubAuthHeaderTests {
    private let resolver = FakeResolver(table: [
        "api.github.com": [IPAddress.parseLiteral("140.82.112.6")!],
        "codeload.github.com": [IPAddress.parseLiteral("140.82.112.9")!],
    ])

    @Test func theTokenGoesToTheAPIHopButNotTheRedirectTarget() async throws {
        GitHubRedirectProtocol.reset()
        let fetcher = URLSessionAssetFetcher(configure: { $0.protocolClasses = [GitHubRedirectProtocol.self] })
        let start = URL(string: "https://api.github.com/repos/o/r/tarball/abc")!
        let (url, hop) = try await GuardedHops.follow(start, maxBytes: 1 << 20, fetcher: fetcher, resolver: resolver,
                                                      headers: GitHubAuth.headers(token: "secret-token"))
        #expect(url.host == "codeload.github.com")
        guard case .body(let status, _, _, _, _) = hop else { Issue.record("expected a body"); return }
        #expect(status == 200)
        let seen = GitHubRedirectProtocol.requests()
        #expect(seen.map(\.host) == ["api.github.com", "codeload.github.com"])
        #expect(seen[0].authorization == "Bearer secret-token")
        #expect(seen[1].authorization == nil)
        #expect(seen[0].apiVersion == GitHubAuth.apiVersion)
    }

    @Test func guardedFetchPassesHeadersOnEveryHop() async throws {
        let fetcher = HeaderRecordingFetcher()
        let fetch = GuardedFetch(fetcher: fetcher, resolver: resolver)
        _ = try await fetch.data(URL(string: "https://api.github.com/repos/o/r")!, maxBytes: 1024,
                                 headers: GitHubAuth.headers(token: "t", accept: GitHubAuth.shaAccept))
        let seen = fetcher.seen()
        #expect(seen.count == 1)
        #expect(seen[0]["Authorization"] == "Bearer t")
        #expect(seen[0]["Accept"] == GitHubAuth.shaAccept)
    }

    @Test(arguments: ["http://api.github.com/x", "https://api.github.com.evil.com/x", "https://api.github.com:8443/x",
                      "https://codeload.github.com/x", "https://user@api.github.com/x", "https://github.com/x"])
    func noTokenLeavesTheAPIHost(_ text: String) {
        #expect(GitHubAuth.headers(token: "t")(URL(string: text)!)["Authorization"] == nil)
    }

    @Test(arguments: ["https://api.github.com/x", "https://API.GitHub.com/x", "https://api.github.com:443/x"])
    func theTokenGoesToTheAPIHost(_ text: String) {
        #expect(GitHubAuth.headers(token: "t")(URL(string: text)!)["Authorization"] == "Bearer t")
    }

    @Test(arguments: [nil, "", "bad\r\nX-Evil: 1", "has space"])
    func aMissingOrMalformedTokenSendsNone(_ token: String?) {
        #expect(GitHubAuth.headers(token: token)(URL(string: "https://api.github.com/x")!)["Authorization"] == nil)
    }
}

/// Records what each fetch was asked to send, and answers with a small body from a public peer.
final class HeaderRecordingFetcher: AssetFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var headers: [[String: String]] = []

    func seen() -> [[String: String]] { lock.withLock { headers } }

    func get(_ url: URL) async throws -> AssetHop { try await get(url, maxBytes: .max, headers: [:]) }

    func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop {
        lock.withLock { self.headers.append(headers) }
        let stream = AsyncThrowingStream<Data, Error> { $0.yield(Data("{}".utf8)); $0.finish() }
        return .body(status: 200, contentLength: 2, chunks: stream, remoteAddress: { IPAddress.parseLiteral("140.82.112.6") })
    }
}

/// `api.github.com` answers 302 to a codeload URL; codeload answers 200. Every request is recorded.
final class GitHubRedirectProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable { let host: String?; let authorization: String?; let apiVersion: String? }
    nonisolated(unsafe) private static var seen: [Seen] = []
    private static let lock = NSLock()

    static func reset() { lock.withLock { seen = [] } }
    static func requests() -> [Seen] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("github.com") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock {
            Self.seen.append(Seen(host: url.host, authorization: request.value(forHTTPHeaderField: "Authorization"),
                                  apiVersion: request.value(forHTTPHeaderField: "X-GitHub-Api-Version")))
        }
        if url.host == "api.github.com" {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": "https://codeload.github.com/o/r/legacy.tar.gz/abc?token=signed"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        } else {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "3"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("tar".utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
