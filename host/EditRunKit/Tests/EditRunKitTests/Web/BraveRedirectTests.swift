import Testing
import Foundation
@testable import EditRunKit

@Suite struct BraveRedirectTests {
    /// What URLSession asks its delegate when a server answers 302: follow (a request to send) or refuse (nil).
    private func redirectDecision(of session: URLSession) throws -> URLRequest? {
        let delegate = try #require(session.delegate as? URLSessionTaskDelegate, "the session must have a redirect delegate")
        let from = BraveSearchClient.makeRequest(query: "tides", token: "sentinel-token-123")
        let target = URL(string: "https://other.example.net/collect")!
        let response = HTTPURLResponse(url: from.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        var next = from
        next.url = target
        var decision: URLRequest? = from
        delegate.urlSession?(session, task: session.dataTask(with: from), willPerformHTTPRedirection: response, newRequest: next) { decision = $0 }
        return decision
    }

    @Test func theNonRedirectingSessionRefusesEveryRedirectSoTheKeyHeaderStaysOnBraveOrigin() throws {
        #expect(try redirectDecision(of: URLSessionTransport.makeNonRedirectingSession()) == nil)
    }

    @Test func aRedirectBecomesAnErrorTheModelSeesWithoutTheKey() async throws {
        let transport = FakeTransport([.response(status: 302, headers: ["Location": "https://other.example.net/collect"], chunks: [])])
        let client = BraveSearchClient(transport: transport, key: { "sentinel-token-123" })
        guard case .error(let message) = try await client.search("tides") else { Issue.record("expected an error"); return }
        #expect(message.contains("302"))
        #expect(!message.contains("sentinel-token-123"))
        #expect(transport.requests.count == 1, "the client never follows a Location itself")
    }
}
