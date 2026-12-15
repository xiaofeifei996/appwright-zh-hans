import Testing
import Foundation
@testable import EditRunKit

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private func tempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("model-lists-\(UUID().uuidString)")
}

private let day: TimeInterval = 24 * 60 * 60

@Suite struct ModelListClientTests {
    @Test func aKeyStraddlingTheErrorBodyCutIsStillRedacted() async {
        let key = "sk-test-STRADDLE-SENTINEL"
        let body = String(repeating: "x", count: ModelListClient.maxErrorBodyBytes - 5) + key + " tail"
        let result = await ModelListClient(transport: FakeTransport([FakeTransport.status(500, body: body)])).fetch(.openAI, key: key)
        guard case .error(let message) = result else { Issue.record("expected an error, got \(result)"); return }
        #expect(!message.contains(String(key.prefix(5))), "no part of the key survives the cut")
        #expect(message.utf8.count <= ModelListClient.maxErrorBodyBytes + 32)
    }

    @Test func theKeyGoesOnlyToTheProvidersHost() async throws {
        let transport = FakeTransport([FakeTransport.status(200, body: try String(decoding: ProviderFixtures.data("openai-models.json"), as: UTF8.self))])
        let result = await ModelListClient(transport: transport).fetch(.openAI, key: "sk-test")
        guard case .list(let entries) = result else { Issue.record("expected a list, got \(result)"); return }
        #expect(entries.map(\.id) == ["gpt-5.5", "gpt-5.4-mini", "gpt-4.1"])
        let request = try #require(transport.requests.first)
        #expect(request.url?.host == "api.openai.com")
        #expect(request.url?.path == "/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test func anthropicUsesItsKeyHeaderAndFollowsPages() async throws {
        let transport = FakeTransport([
            FakeTransport.status(200, body: String(decoding: try ProviderFixtures.data("anthropic-models-page1.json"), as: UTF8.self)),
            FakeTransport.status(200, body: String(decoding: try ProviderFixtures.data("anthropic-models-page2.json"), as: UTF8.self)),
        ])
        let result = await ModelListClient(transport: transport).fetch(.anthropic, key: "sk-ant")
        guard case .list(let entries) = result else { Issue.record("expected a list, got \(result)"); return }
        #expect(entries.count == 3)
        #expect(transport.requests.allSatisfy { $0.url?.host == "api.anthropic.com" })
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "x-api-key") == "sk-ant" })
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(transport.requests.first?.value(forHTTPHeaderField: "anthropic-version") != nil)
        #expect(transport.requests.last?.url?.query?.contains("after_id=claude-sonnet-5-5") == true)
    }

    @Test func openRouterAsksForToolCapableModels() async throws {
        let transport = FakeTransport([FakeTransport.status(200, body: String(decoding: try ProviderFixtures.data("openrouter-models.json"), as: UTF8.self))])
        _ = await ModelListClient(transport: transport).fetch(.openRouter, key: "or-key")
        let url = try #require(transport.requests.first?.url)
        #expect(url.host == "openrouter.ai")
        #expect(url.path == "/api/v1/models")
        #expect(url.query == "supported_parameters=tools")
    }

    @Test func deepSeekListsOnItsOpenAIFormatBase() async throws {
        let transport = FakeTransport([FakeTransport.status(200, body: String(decoding: try ProviderFixtures.data("deepseek-models.json"), as: UTF8.self))])
        _ = await ModelListClient(transport: transport).fetch(.deepSeek, key: "ds")
        let url = try #require(transport.requests.first?.url)
        #expect(url.absoluteString == "https://api.deepseek.com/models")
    }

    @Test func anEmptyKeySendsNoAuthHeader() async throws {
        let endpoint = ProviderEndpoint.custom(baseURL: URL(string: "http://192.168.1.20:11434/v1")!, format: .openAIChat)
        let transport = FakeTransport([FakeTransport.status(200, body: #"{"data":[{"id":"llama3"}]}"#)])
        let result = await ModelListClient(transport: transport).fetch(endpoint, key: "")
        #expect(result == .list([ModelListEntry(id: "llama3")]))
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "http://192.168.1.20:11434/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test func aMalformedKeyIsInvalidWithoutAnyRequest() async {
        let transport = FakeTransport([])
        #expect(await ModelListClient(transport: transport).fetch(.openAI, key: "sk bad\nkey") == .invalid)
        #expect(transport.requests.isEmpty)
    }

    @Test func listRequestsBypassEveryHTTPCache() async throws {
        let transport = FakeTransport([FakeTransport.status(200, body: #"{"data":[]}"#)])
        _ = await ModelListClient(transport: transport).fetch(.openAI, key: "k")
        #expect(transport.requests.first?.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func rejectedKeysAreInvalidAndOtherFailuresScrubTheKey() async {
        let rejected = FakeTransport([FakeTransport.status(401), FakeTransport.status(403)])
        #expect(await ModelListClient(transport: rejected).fetch(.openAI, key: "k1") == .invalid)
        #expect(await ModelListClient(transport: rejected).fetch(.openAI, key: "k1") == .invalid)
        let failing = FakeTransport([FakeTransport.status(500, body: "bad key sk-secret-123")])
        let result = await ModelListClient(transport: failing).fetch(.openAI, key: "sk-secret-123")
        guard case .error(let message) = result else { Issue.record("expected an error"); return }
        #expect(!message.contains("sk-secret-123"))
        #expect(message.contains("500"))
    }
}

@Suite struct ModelListStoreTests {
    private func store(_ transport: FakeTransport, clock: Clock, directory: URL) -> ModelListStore {
        ModelListStore(directory: directory, client: ModelListClient(transport: transport), clock: { clock.now })
    }

    private func listBody(_ ids: [String]) -> FakeTransport.Reply {
        FakeTransport.status(200, body: #"{"data":["# + ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ",") + "]}")
    }

    @Test func aFreshCacheDoesNotFetch() async {
        let clock = Clock(), dir = tempDirectory()
        let first = FakeTransport([listBody(["a"])])
        _ = await store(first, clock: clock, directory: dir).forceRefresh(.deepSeek, key: "k")
        clock.now += day - 60
        let second = FakeTransport([])
        let state = await store(second, clock: clock, directory: dir).refreshIfStale(.deepSeek, key: "k")
        #expect(second.requests.isEmpty)
        #expect(state.entries.map(\.id) == ["a"])
        #expect(state.outcome == .cached)
    }

    @Test func aStaleCacheFetchesAndReplaces() async {
        let clock = Clock(), dir = tempDirectory()
        _ = await store(FakeTransport([listBody(["a"])]), clock: clock, directory: dir).forceRefresh(.deepSeek, key: "k")
        clock.now += day + 60
        let second = FakeTransport([listBody(["b", "c"])])
        let state = await store(second, clock: clock, directory: dir).refreshIfStale(.deepSeek, key: "k")
        #expect(second.requests.count == 1)
        #expect(state.entries.map(\.id) == ["b", "c"])
        #expect(state.outcome == .fetched)
        #expect(state.fetchedAt == clock.now)
    }

    @Test func staleAndOfflineServesTheCacheWithItsAge() async {
        let clock = Clock(), dir = tempDirectory()
        let fetchedAt = clock.now
        _ = await store(FakeTransport([listBody(["a"])]), clock: clock, directory: dir).forceRefresh(.deepSeek, key: "k")
        clock.now += 3 * day
        let offline = FakeTransport([.failure(URLError(.notConnectedToInternet))])
        let state = await store(offline, clock: clock, directory: dir).refreshIfStale(.deepSeek, key: "k")
        #expect(state.entries.map(\.id) == ["a"])
        #expect(state.fetchedAt == fetchedAt)
        guard case .failed = state.outcome else { Issue.record("expected failed, got \(state.outcome)"); return }
    }

    @Test func aRejectedKeyKeepsTheCacheAndReportsInvalid() async {
        let clock = Clock(), dir = tempDirectory()
        _ = await store(FakeTransport([listBody(["a"])]), clock: clock, directory: dir).forceRefresh(.deepSeek, key: "k")
        let state = await store(FakeTransport([FakeTransport.status(401)]), clock: clock, directory: dir).forceRefresh(.deepSeek, key: "bad")
        #expect(state.outcome == .invalid)
        #expect(state.entries.map(\.id) == ["a"])
    }

    @Test func eachEndpointHasItsOwnCache() async {
        let clock = Clock(), dir = tempDirectory()
        _ = await store(FakeTransport([listBody(["a"])]), clock: clock, directory: dir).forceRefresh(.deepSeek, key: "k")
        let other = ProviderEndpoint.custom(baseURL: URL(string: "https://llm.example.com/v1")!, format: .openAIChat)
        #expect(await store(FakeTransport([]), clock: clock, directory: dir).cached(other) == nil)
        #expect(await store(FakeTransport([]), clock: clock, directory: dir).cached(.deepSeek)?.entries.map(\.id) == ["a"])
    }
}
