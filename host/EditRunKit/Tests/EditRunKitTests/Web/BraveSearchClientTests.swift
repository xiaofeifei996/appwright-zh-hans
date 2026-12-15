import Testing
import Foundation
@testable import EditRunKit

private let braveSentinelKey = "BSA-SENTINEL-KEY-0123456789"

@Suite struct BraveSearchClientTests {
    private func client(_ transport: FakeTransport, key: String? = braveSentinelKey) -> BraveSearchClient {
        BraveSearchClient(transport: transport, key: { key })
    }

    private func fixtureReply(_ name: String, status: Int) throws -> FakeTransport.Reply {
        .response(status: status, chunks: [try WebFixtures.data(name)])
    }

    private func errorText(_ result: WebSearchResult) -> String? {
        if case .error(let message) = result { return message }
        return nil
    }

    @Test func theRequestCarriesTheQueryFiveResultsAndTheTokenHeader() async throws {
        let transport = FakeTransport([try fixtureReply("brave-ok.json", status: 200)])
        _ = try await client(transport).search("tide api")
        let request = try #require(transport.requests.first)
        let requestURL = try #require(request.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "api.search.brave.com")
        #expect(components.path == "/res/v1/web/search")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == ["q": "tide api", "count": "5", "text_decorations": "false", "extra_snippets": "false"])
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "X-Subscription-Token") == braveSentinelKey)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func fiveResultsComeBackCleanWithShortSnippets() async throws {
        let transport = FakeTransport([try fixtureReply("brave-ok.json", status: 200)])
        guard case .results(let hits) = try await client(transport).search("tide api") else { Issue.record("no results"); return }
        #expect(hits.count == 5)
        #expect(hits[0].title == "Tide API docs 1 & examples")
        #expect(hits[0].url == "https://api1.example.org/docs/tides")
        for hit in hits {
            #expect(!hit.snippet.contains("<"))
            #expect(!hit.snippet.contains("&amp;"))
            #expect(!hit.snippet.contains("&#x27;"))
            #expect(hit.snippet.count <= 200)
        }
        #expect(hits[0].snippet.hasPrefix("Tide predictions for station 1 & nearby ports, with high and low water times"))
        #expect(hits[0].snippet.hasSuffix("…"))
    }

    @Test func anEmptyResultSetIsAnEmptyList() async throws {
        let transport = FakeTransport([try fixtureReply("brave-empty.json", status: 200)])
        #expect(try await client(transport).search("zzzxqj") == .results([]))
    }

    @Test(arguments: [nil, "", "   "] as [String?])
    func noKeyIsATextErrorAndNothingIsSent(key: String?) async throws {
        let transport = FakeTransport([])
        let text = errorText(try await client(transport, key: key).search("tides"))
        #expect(text?.contains("Settings") == true)
        #expect(transport.requests.isEmpty)
    }

    @Test(arguments: [("brave-422.json", 422), ("brave-422.json", 401), ("brave-422.json", 403)])
    func aRejectedKeyIsReportedAsInvalid(fixture: String, status: Int) async throws {
        let transport = FakeTransport([try fixtureReply(fixture, status: status)])
        #expect(errorText(try await client(transport).search("tides"))?.contains("key was rejected") == true)
    }

    @Test func aMissingPlanIsReportedAsSuch() async throws {
        let transport = FakeTransport([try fixtureReply("brave-404.json", status: 404)])
        #expect(errorText(try await client(transport).search("tides"))?.contains("plan") == true)
    }

    @Test func quotaAndRateLimitsAreToldApart() async throws {
        let quota = errorText(try await client(FakeTransport([try fixtureReply("brave-429-quota.json", status: 429)])).search("tides"))
        let rate = errorText(try await client(FakeTransport([try fixtureReply("brave-429-rate.json", status: 429)])).search("tides"))
        #expect(quota?.contains("quota") == true)
        #expect(rate?.contains("rate limit") == true)
        #expect(quota != rate)
    }

    @Test func offlineIsATextError() async throws {
        let transport = FakeTransport([.failure(URLError(.notConnectedToInternet))])
        #expect(errorText(try await client(transport).search("tides"))?.contains("offline") == true)
    }

    @Test func cancellationIsRethrown() async throws {
        let transport = FakeTransport([.failure(URLError(.cancelled))])
        await #expect(throws: CancellationError.self) { try await client(transport).search("tides") }
    }

    @Test func aGarbledBodyIsAnUnreadableResponse() async throws {
        let transport = FakeTransport([.response(status: 200, chunks: [Data("<html>".utf8)])])
        #expect(errorText(try await client(transport).search("tides"))?.contains("unreadable") == true)
    }

    @Test func anOversizedBodyIsRefused() async throws {
        let chunk = Data(repeating: 0x20, count: 256 * 1024)
        let transport = FakeTransport([.response(status: 200, chunks: [chunk, chunk, chunk])])
        #expect(errorText(try await client(transport).search("tides"))?.contains("too large") == true)
    }

    @Test func theQueryIsTrimmedAndCappedAtFourHundredCharacters() async throws {
        let transport = FakeTransport([try fixtureReply("brave-empty.json", status: 200)])
        _ = try await client(transport).search("  " + String(repeating: "a", count: 900) + "  ")
        let url = try #require(transport.requests.first?.url)
        let q = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        #expect(q.count == 400)
        let blank = FakeTransport([])
        #expect(errorText(try await client(blank).search("   ")) != nil)
        #expect(blank.requests.isEmpty)
    }

    @Test func aMalformedKeyIsRefusedBeforeItReachesAHeader() async throws {
        let transport = FakeTransport([])
        #expect(errorText(try await client(transport, key: "bad\r\nX-Evil: 1").search("tides")) != nil)
        #expect(transport.requests.isEmpty)
    }

    @Test func theKeyNeverAppearsInErrorsDescriptionsOrTheRedactedRequest() async throws {
        var texts: [String] = []
        for reply in [FakeTransport.status(422), FakeTransport.status(401), FakeTransport.status(404), FakeTransport.status(429), FakeTransport.status(500), .failure(URLError(.timedOut)),
                      try fixtureReply("brave-422.json", status: 422)] {
            let transport = FakeTransport([reply])
            if let text = errorText(try await client(transport).search("tides")) { texts.append(text) }
        }
        let transport = FakeTransport([try fixtureReply("brave-ok.json", status: 200)])
        let brave = client(transport)
        _ = try await brave.search("tides")
        let request = try #require(transport.requests.first)
        texts += [BraveSearchClient.redactedDescription(request), brave.description, brave.debugDescription, String(reflecting: brave), "\(Mirror(reflecting: brave).children.map { "\($0)" })"]
        #expect(texts.count == 12)
        for text in texts { #expect(!text.contains(braveSentinelKey)) }
        #expect(BraveSearchClient.redactedDescription(request).contains("<redacted>"))
    }

    @Test func resultsReadAsANumberedListForTheModel() {
        let text = WebSearchFormatter.text(query: "tide api", hits: [.init(title: "A", url: "https://a.example/", snippet: "about a")])
        #expect(text == "Web results for “tide api”:\n1. A\n   https://a.example/\n   about a")
        #expect(WebSearchFormatter.text(query: "x", hits: []) == "No web results for “x”. Try different words.")
    }
}
