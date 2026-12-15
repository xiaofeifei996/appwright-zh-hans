import Testing
import Foundation
@testable import EditRunKit

private struct OnePage: WebPageFetching {
    func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError> {
        let html = "<html><body><article><p>\(String(repeating: "A readable sentence about tides. ", count: 20))</p></article></body></html>"
        return .success(FetchedPage(finalURL: url, kind: .html, text: html, bytes: html.utf8.count))
    }
}

private final class MemoryCache: WebPageCaching, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: PageDocument] = [:]
    func get(_ url: String) -> PageDocument? { lock.withLock { store[url] } }
    func put(requested: String, document: PageDocument) { lock.withLock { store[requested] = document } }
}

private let readable = PageDocument(title: "T", finalURL: "https://a.example/x",
                                    sections: [.init(heading: nil, level: 0, markdown: String(repeating: "A readable sentence. ", count: 20))], links: [])

@Suite struct ExtractionBudgetTests {
    @Test func aParseThatOutlastsTheBudgetBecomesATooComplexAnswerAndIsNotCached() async throws {
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let cache = MemoryCache()
        let reader = WebPageReader(fetcher: OnePage(), cache: cache, extractionBudget: .seconds(5),
                                   sleep: { _ in }, // the budget has already elapsed
                                   extract: { _ in release.wait(); defer { finished.signal() }; return readable })
        let result = try await reader.read(url: "https://a.example/x", slice: .outline)
        #expect(result == .error(WebPageReader.tooComplexNotice))
        #expect(cache.get("https://a.example/x") == nil)
        release.signal() // the abandoned work may finish; its result is dropped
        #expect(finished.wait(timeout: .now() + 10) == .success)
        #expect(cache.get("https://a.example/x") == nil, "a late result is not stored either")
    }

    @Test func theNoticeSaysThePageIsTooComplexToRead() {
        #expect(WebPageReader.tooComplexNotice.hasPrefix("This page is too complex to read"))
    }

    @Test func aParseThatFinishesInTimeReturnsThePageWithoutWaitingForTheTimer() async throws {
        let reader = WebPageReader(fetcher: OnePage(), cache: MemoryCache(), extractionBudget: .seconds(3600),
                                   sleep: { try await Task.sleep(for: $0) }, extract: { _ in readable })
        guard case .page(let text, _, _, _) = try await reader.read(url: "https://a.example/x", slice: .outline) else {
            Issue.record("expected a page"); return
        }
        #expect(text.contains("A readable sentence."))
    }

    @Test func aCancelledReadStopsWaitingForTheParse() async throws {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let reader = WebPageReader(fetcher: OnePage(), cache: MemoryCache(), extractionBudget: .seconds(3600),
                                   sleep: { try await Task.sleep(for: $0) }, extract: { _ in started.signal(); release.wait(); return readable })
        let task = Task { try await reader.read(url: "https://a.example/x", slice: .outline) }
        await withCheckedContinuation { continuation in // the parse is under way
            DispatchQueue.global().async { started.wait(); continuation.resume() }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        release.signal()
    }
}
