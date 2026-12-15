import Foundation

public enum WebReadResult: Equatable, Sendable {
    /// `bytes` is the size of `text`, which is what reached the model.
    case page(text: String, title: String, host: String, bytes: Int)
    case error(String)
}

public protocol WebPageReading: Sendable {
    func read(url: String, slice: PageSlice) async throws -> WebReadResult
}

/// Cache-first page read: fetch, extract and store on a miss, then cut the requested slice. Every failure becomes text
/// the model can act on; only cancellation is rethrown.
public struct WebPageReader: WebPageReading {
    static let javaScriptNotice = "This page needs JavaScript to show its content, so it can't be read here. Try another source."

    static let tooComplexNotice = WebReadError.tooComplex.message

    private let fetcher: any WebPageFetching
    private let cache: any WebPageCaching
    private let extractionBudget: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let extract: @Sendable (FetchedPage) -> PageDocument

    /// `extractionBudget` bounds parse plus render of one page; `sleep` and `extract` are seams for tests.
    public init(fetcher: any WebPageFetching, cache: any WebPageCaching) {
        self.init(fetcher: fetcher, cache: cache, extractionBudget: .seconds(5),
                  sleep: { try await Task.sleep(for: $0) }, extract: Self.extract)
    }

    init(fetcher: any WebPageFetching, cache: any WebPageCaching, extractionBudget: Duration,
         sleep: @escaping @Sendable (Duration) async throws -> Void, extract: @escaping @Sendable (FetchedPage) -> PageDocument) {
        self.fetcher = fetcher; self.cache = cache
        self.extractionBudget = extractionBudget; self.sleep = sleep; self.extract = extract
    }

    public func read(url rawURL: String, slice: PageSlice) async throws -> WebReadResult {
        let requested = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: requested), url.host != nil else { return .error(WebReadError.invalidURL.message) }
        guard url.scheme?.lowercased() == "https" else { return .error(WebReadError.notHTTPS.message) }
        let document: PageDocument
        if let hit = cache.get(requested) {
            document = hit
        } else {
            switch await load(url) {
            case .failure(let error):
                try Task.checkCancellation()
                return .error(error.message)
            case .success(let loaded):
                if loaded.kind == .html, loaded.document.characterCount < PageExtractor.minReadableCharacters {
                    return .error(Self.javaScriptNotice)
                }
                cache.put(requested: requested, document: loaded.document)
                document = loaded.document
            }
        }
        switch PageSlicer.slice(document, slice) {
        case .error(let message): return .error(message)
        case .text(let text):
            let host = URL(string: document.finalURL)?.host ?? url.host ?? ""
            return .page(text: text, title: PageSlicer.displayTitle(document), host: host, bytes: text.utf8.count)
        }
    }

    private func load(_ url: URL) async -> Result<(document: PageDocument, kind: PageKind), WebReadError> {
        switch await fetcher.fetch(url) {
        case .failure(let error): return .failure(error)
        case .success(let page):
            guard let document = await extractWithinBudget(page) else { return .failure(.tooComplex) }
            return .success((document, page.kind))
        }
    }

    /// Parse and render on a thread of their own, raced against `extractionBudget`. The work is synchronous and can't be
    /// stopped, so on timeout (or cancellation) the read gives up and the thread's late result is dropped. It gets its
    /// own thread, not a pool thread, so abandoned work can't starve Swift concurrency, and a known stack size.
    private func extractWithinBudget(_ page: FetchedPage) async -> PageDocument? {
        let (extract, sleep, budget) = (self.extract, self.sleep, extractionBudget)
        let race = ExtractionRace()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<PageDocument?, Never>) in
                race.install(continuation)
                let timer = Task {
                    do { try await sleep(budget); race.finish(nil) } catch {} // a cancelled timer is not a timeout
                }
                let worker = Thread {
                    let document = extract(page)
                    timer.cancel()
                    race.finish(document)
                }
                worker.stackSize = Self.extractionStackBytes
                worker.qualityOfService = .userInitiated
                worker.start()
            }
        } onCancel: {
            race.finish(nil)
        }
    }

    private static let extractionStackBytes = 1 << 20

    static func extract(_ page: FetchedPage) -> PageDocument {
        switch page.kind {
        case .html: PageExtractor.extract(html: page.text, finalURL: page.finalURL)
        case .text, .markdown, .json:
            PageExtractor.plain(page.text, kind: page.kind, title: plainTitle(page), finalURL: page.finalURL)
        }
    }

    private static func plainTitle(_ page: FetchedPage) -> String {
        let name = page.finalURL.lastPathComponent
        let host = page.finalURL.host ?? ""
        return name.isEmpty || name == "/" ? host : "\(name) — \(host)"
    }
}

/// First result wins: the extraction finishing or the budget running out. Safe against either arriving before the
/// continuation exists, and against the loser arriving after.
private final class ExtractionRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PageDocument?, Never>?
    private var early: PageDocument??
    private var isFinished = false

    func install(_ continuation: CheckedContinuation<PageDocument?, Never>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(returning: early)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ document: PageDocument?) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        isFinished = true
        guard let waiting = continuation else { early = .some(document); lock.unlock(); return }
        continuation = nil
        lock.unlock()
        waiting.resume(returning: document)
    }
}
