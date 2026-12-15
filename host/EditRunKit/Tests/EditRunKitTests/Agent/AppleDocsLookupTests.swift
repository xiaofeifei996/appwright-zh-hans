import Testing
import Foundation
@testable import EditRunKit

private final class FakeFetcher: DocsFetching, @unchecked Sendable {
    var result: Result<(status: Int, data: Data), Error>
    private(set) var urls: [URL] = []
    init(_ result: Result<(status: Int, data: Data), Error>) { self.result = result }
    func fetch(_ url: URL) async throws -> (status: Int, data: Data) {
        urls.append(url)
        return try result.get()
    }
}

private final class MemoryCache: DocsCaching, @unchecked Sendable {
    var store: [String: DocsPage] = [:]
    func get(_ path: String) -> DocsPage? { store[path] }
    func put(_ path: String, _ page: DocsPage) { store[path] = page }
}

private let goodJSON = Data(#"{"metadata":{"title":"List","modules":[{"name":"FakeKit"}]}}"#.utf8)
private let path = "documentation/swiftui/view/padding(_:_:)"

struct AppleDocsLookupTests {
    @Test func notFoundNamesTheParentPage() async throws {
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.success((404, Data()))), cache: MemoryCache())
        let result = try await lookup.lookup(path)
        #expect(result == .error("Couldn't load \(path) (404). Try a parent page such as documentation/swiftui/view."))
    }

    @Test func offlineReportsOffline() async throws {
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.failure(URLError(.notConnectedToInternet))), cache: MemoryCache())
        let result = try await lookup.lookup("documentation/swiftui")
        #expect(result == .error("Couldn't load documentation/swiftui (offline). Try a parent page such as documentation."))
    }

    @Test func unreadablePageReportsIt() async throws {
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.success((200, Data("<html>".utf8)))), cache: MemoryCache())
        guard case .error(let message) = try await lookup.lookup("documentation/swiftui/list") else { Issue.record("expected error"); return }
        #expect(message.contains("(unreadable page)"))
    }

    @Test func successIsCachedAndCacheHitSkipsFetcher() async throws {
        let fetcher = FakeFetcher(.success((200, goodJSON)))
        let cache = MemoryCache()
        let lookup = AppleDocsLookup(fetcher: fetcher, cache: cache)
        let first = try await lookup.lookup("documentation/swiftui/list")
        guard case .page(let page) = first else { Issue.record("expected page"); return }
        #expect(page.title == "List")
        #expect(cache.store["documentation/swiftui/list"] == page)
        #expect(try await lookup.lookup("documentation/swiftui/list") == first)
        #expect(fetcher.urls.count == 1)
        #expect(fetcher.urls.first == DocsPath.url(for: "documentation/swiftui/list"))
    }

    @Test func failuresAreNotCached() async throws {
        let cache = MemoryCache()
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.success((404, Data()))), cache: cache)
        _ = try await lookup.lookup("documentation/swiftui/nope")
        #expect(cache.store.isEmpty)
    }

    @Test func invalidPathNeverReachesTheFetcher() async throws {
        let fetcher = FakeFetcher(.success((200, goodJSON)))
        let result = try await AppleDocsLookup(fetcher: fetcher, cache: MemoryCache()).lookup("https://evil.example/x")
        guard case .error = result else { Issue.record("expected error"); return }
        #expect(fetcher.urls.isEmpty)
    }

    @Test func cancellationIsRethrown() async throws {
        let fetcher = FakeFetcher(.failure(CancellationError()))
        let lookup = AppleDocsLookup(fetcher: fetcher, cache: MemoryCache())
        await #expect(throws: CancellationError.self) { _ = try await lookup.lookup("documentation/swiftui/list") }
    }

    @Test func redirectsOnlyToAppleDocsHost() {
        #expect(URLSessionDocsFetcher.isAllowedRedirect(URL(string: "https://developer.apple.com/tutorials/data/x.json")!))
        #expect(!URLSessionDocsFetcher.isAllowedRedirect(URL(string: "https://evil.example/x.json")!))
        #expect(!URLSessionDocsFetcher.isAllowedRedirect(URL(string: "http://developer.apple.com/x.json")!))
        #expect(!URLSessionDocsFetcher.isAllowedRedirect(URL(string: "https://developer.apple.com.evil.example/x")!))
    }

    @Test func oversizedResponseIsRejectedAndNotCached() async throws {
        let big = Data(repeating: 0x20, count: AppleDocsLookup.maxResponseBytes + 1)
        let cache = MemoryCache()
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.success((200, big))), cache: cache)
        guard case .error(let message) = try await lookup.lookup("documentation/swiftui/list") else { Issue.record("expected error"); return }
        #expect(message.contains("(page too large)"))
        #expect(cache.store.isEmpty)
    }

    @Test func fetcherOverflowErrorMapsToPageTooLarge() async throws {
        let lookup = AppleDocsLookup(fetcher: FakeFetcher(.failure(DocsFetchError.tooLarge)), cache: MemoryCache())
        guard case .error(let message) = try await lookup.lookup("documentation/swiftui/list") else { Issue.record("expected error"); return }
        #expect(message.contains("(page too large)"))
    }

    @Test func realFetcherDoesNotLeakItsSession() {
        weak var weakFetcher: URLSessionDocsFetcher?
        do {
            let fetcher = URLSessionDocsFetcher()
            weakFetcher = fetcher
        }
        #expect(weakFetcher == nil)
    }

    @Test func bodyReaderReturnsEveryByteInOrderAcrossChunks() async throws {
        let body = Data((0..<2_500).map { UInt8($0 % 251) })
        let data = try await URLSessionDocsFetcher.collect(AsyncStream { c in body.forEach { c.yield($0) }; c.finish() },
                                                           limit: 10_000, chunkSize: 1_000)
        #expect(data == body)
    }

    @Test func bodyReaderStopsOnceAChunkTakesTheBodyPastTheLimit() async {
        let consumed = Counter()
        let stream = AsyncStream<UInt8> { c in (0..<10_000).forEach { _ in c.yield(1) }; c.finish() }
        await #expect(throws: DocsFetchError.tooLarge) {
            try await URLSessionDocsFetcher.collect(stream.map { consumed.increment(); return $0 }, limit: 2_500, chunkSize: 1_000)
        }
        // Checked per chunk: it reads up to the chunk that crosses the limit and no further.
        #expect(consumed.value == 3_000)
    }

    @Test func aBodyExactlyAtTheLimitIsAccepted() async throws {
        let stream = AsyncStream<UInt8> { c in (0..<2_000).forEach { _ in c.yield(1) }; c.finish() }
        let data = try await URLSessionDocsFetcher.collect(stream, limit: 2_000, chunkSize: 1_000)
        #expect(data.count == 2_000)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
