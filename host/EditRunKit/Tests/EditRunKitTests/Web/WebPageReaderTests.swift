import Testing
import Foundation
@testable import EditRunKit

private final class FakeWebFetcher: WebPageFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [URL] = []
    private let respond: @Sendable (URL) -> Result<FetchedPage, WebReadError>

    init(respond: @escaping @Sendable (URL) -> Result<FetchedPage, WebReadError>) { self.respond = respond }

    var fetchCount: Int { lock.withLock { calls.count } }

    func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError> {
        lock.withLock { calls.append(url) }
        return respond(url)
    }
}

private final class MemoryCache: WebPageCaching, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: PageDocument] = [:]
    func get(_ url: String) -> PageDocument? { lock.withLock { store[FileWebPageCache.key(url)] } }
    func put(requested: String, document: PageDocument) {
        lock.withLock { store[FileWebPageCache.key(requested)] = document; store[FileWebPageCache.key(document.finalURL)] = document }
    }
}

private func page(_ name: String, kind: PageKind = .html) throws -> @Sendable (URL) -> Result<FetchedPage, WebReadError> {
    let text = try WebFixtures.text(name)
    let bytes = try WebFixtures.data(name).count
    return { url in .success(FetchedPage(finalURL: url, kind: kind, text: text, bytes: bytes)) }
}

@Suite struct WebPageReaderTests {
    private func reader(_ fetcher: FakeWebFetcher, cache: any WebPageCaching = MemoryCache()) -> WebPageReader {
        WebPageReader(fetcher: fetcher, cache: cache)
    }

    @Test func aSectionReadAfterAnOutlineReadUsesTheCache() async throws {
        let fetcher = FakeWebFetcher(respond: try page("docs-page.html"))
        let reader = reader(fetcher)
        let url = "https://docs.example.com/guide"
        guard case .page(let outline, let title, let host, _) = try await reader.read(url: url, slice: .outline) else { Issue.record("no page"); return }
        #expect(outline.contains("Outline"))
        #expect(title == "TideKit Guide — Documentation")
        #expect(host == "docs.example.com")
        guard case .page(let section, _, _, _) = try await reader.read(url: url, slice: .section(3)) else { Issue.record("no page"); return }
        #expect(section.contains("Quick start"))
        _ = try await reader.read(url: url, slice: .query("cache"))
        #expect(fetcher.fetchCount == 1)
    }

    @Test func aFragmentOfTheSamePageIsACacheHit() async throws {
        let fetcher = FakeWebFetcher(respond: try page("article-blog.html"))
        let reader = reader(fetcher)
        _ = try await reader.read(url: "https://blog.example.com/tides", slice: .outline)
        _ = try await reader.read(url: "https://blog.example.com/tides#fetching", slice: .links)
        #expect(fetcher.fetchCount == 1)
    }

    @Test func aJavaScriptShellGetsTheNoticeAndIsNotCached() async throws {
        let fetcher = FakeWebFetcher(respond: try page("js-shell.html"))
        let reader = reader(fetcher)
        for _ in 0..<2 {
            guard case .error(let message) = try await reader.read(url: "https://app.example.com/", slice: .outline) else { Issue.record("not an error"); return }
            #expect(message.contains("needs JavaScript"))
        }
        #expect(fetcher.fetchCount == 2)
    }

    @Test(arguments: WebFixtures.articles)
    func theDefaultOutputIsAtMostAQuarterOfTheRawHTML(name: String) async throws {
        let fetcher = FakeWebFetcher(respond: try page(name))
        guard case .page(let text, _, _, _) = try await reader(fetcher).read(url: "https://example.com/p", slice: .outline) else { Issue.record("no page"); return }
        let raw = try WebFixtures.data(name).count
        #expect(raw >= 30_000, "\(name) is too clean to mean anything")
        #expect(text.utf8.count * 4 <= raw, "\(name): \(text.utf8.count) of \(raw) bytes")
    }

    @Test func aFetchFailureBecomesTextForTheModel() async throws {
        let fetcher = FakeWebFetcher { _ in .failure(.httpStatus(404)) }
        guard case .error(let message) = try await reader(fetcher).read(url: "https://example.com/gone", slice: .outline) else { Issue.record("not an error"); return }
        #expect(message.contains("404"))
    }

    @Test(arguments: ["not a url", "", "ftp://example.com/x"])
    func aBadURLIsAnErrorWithoutAFetch(url: String) async throws {
        let fetcher = FakeWebFetcher { _ in Issue.record("fetched"); return .failure(.timedOut) }
        guard case .error = try await reader(fetcher).read(url: url, slice: .outline) else { Issue.record("not an error"); return }
    }

    @Test func plainTextAndMarkdownPassThrough() async throws {
        let md = FakeWebFetcher(respond: try page("readme.md", kind: .markdown))
        guard case .page(let outline, _, _, _) = try await reader(md).read(url: "https://example.com/README.md", slice: .outline) else { Issue.record("no page"); return }
        #expect(outline.contains("2. Install"))
        let txt = FakeWebFetcher(respond: try page("plain.txt", kind: .text))
        guard case .page(let body, _, _, _) = try await reader(txt).read(url: "https://example.com/notes.txt", slice: .outline) else { Issue.record("no page"); return }
        #expect(body.contains("High water at 06:12"))
    }

    @Test func aRedirectedURLIsReadFromTheCacheTheSecondTime() async throws {
        let text = try WebFixtures.text("article-blog.html")
        let fetcher = FakeWebFetcher { _ in
            .success(FetchedPage(finalURL: URL(string: "https://blog.example.com/final")!, kind: .html, text: text, bytes: text.utf8.count))
        }
        let reader = reader(fetcher)
        _ = try await reader.read(url: "https://short.example/x", slice: .outline)
        _ = try await reader.read(url: "https://short.example/x", slice: .links)
        #expect(fetcher.fetchCount == 1)
    }

    @Test func cancellationIsRethrown() async throws {
        let fetcher = FakeWebFetcher { _ in .failure(.transport("cancelled")) }
        let reader = reader(fetcher)
        let task = Task { () -> WebReadResult in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader.read(url: "https://example.com/x", slice: .outline)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
