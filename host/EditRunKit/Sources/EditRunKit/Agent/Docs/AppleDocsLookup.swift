import Foundation

public protocol DocsFetching: Sendable {
    func fetch(_ url: URL) async throws -> (status: Int, data: Data)
}

public enum DocsFetchError: Error, Equatable, Sendable { case tooLarge }

public enum DocsResult: Equatable, Sendable {
    case page(DocsPage)
    case error(String)
}

/// Cache-first lookup of one Apple docs page, with every failure turned into text the model can act on.
/// Only cancellation is rethrown.
public struct AppleDocsLookup: Sendable {
    /// Largest response body accepted, enforced by the fetcher while streaming and again here.
    public static let maxResponseBytes = 2 * 1024 * 1024

    let fetcher: DocsFetching
    let cache: DocsCaching

    public init(fetcher: DocsFetching, cache: DocsCaching) {
        self.fetcher = fetcher; self.cache = cache
    }

    public func lookup(_ rawPath: String) async throws -> DocsResult {
        let path: String
        switch DocsPath.validate(rawPath) {
        case .failure(let error): return .error(error.message)
        case .success(let valid): path = valid
        }
        if let hit = cache.get(path) { return .page(hit) }

        let response: (status: Int, data: Data)
        do {
            response = try await fetcher.fetch(DocsPath.url(for: path))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch DocsFetchError.tooLarge {
            return .error(failure(path, "page too large"))
        } catch {
            return .error(failure(path, "offline"))
        }
        guard response.status == 200 else { return .error(failure(path, String(response.status))) }
        guard response.data.count <= Self.maxResponseBytes else { return .error(failure(path, "page too large")) }
        guard let page = try? DocCRenderConverter.convert(response.data, path: path) else {
            return .error(failure(path, "unreadable page"))
        }
        cache.put(path, page)
        return .page(page)
    }

    private func failure(_ path: String, _ reason: String) -> String {
        let parent = path.split(separator: "/").dropLast().joined(separator: "/")
        return "Couldn't load \(path) (\(reason)). Try a parent page such as \(parent)."
    }
}

/// Real fetcher: private ephemeral session (no URL cache, cookies or credentials), 10 s timeout, generic User-Agent,
/// redirects only to https developer.apple.com, body streamed and abandoned past `AppleDocsLookup.maxResponseBytes`.
/// The session retains its delegate until invalidated, so the delegate is a separate object and `deinit` invalidates.
public final class URLSessionDocsFetcher: DocsFetching, @unchecked Sendable {
    public static let timeout: TimeInterval = 10
    public static let userAgent = "EditRun-Docs/1"

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionTransport.makeConfiguration()
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    public static func isAllowedRedirect(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == DocsPath.host
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, URLSessionDocsFetcher.isAllowedRedirect(url) else { return nil }
            return request
        }
    }

    private let session: URLSession

    public init() {
        session = URLSession(configuration: Self.makeConfiguration(), delegate: RedirectGuard(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    public func fetch(_ url: URL) async throws -> (status: Int, data: Data) {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let limit = AppleDocsLookup.maxResponseBytes
        if http.expectedContentLength > Int64(limit) { throw DocsFetchError.tooLarge }
        return (http.statusCode, try await Self.collect(bytes, limit: limit))
    }

    static let chunkSize = 16 * 1024

    /// Gathers the body in chunks and checks the limit once per chunk, not per byte. The body can overshoot the limit
    /// by less than one chunk before this throws; leaving the loop cancels the transfer.
    static func collect<Bytes: AsyncSequence>(_ bytes: Bytes, limit: Int, chunkSize: Int = chunkSize) async throws -> Data
    where Bytes.Element == UInt8 {
        var data = Data()
        var chunk = [UInt8]()
        chunk.reserveCapacity(chunkSize)
        for try await byte in bytes {
            chunk.append(byte)
            guard chunk.count == chunkSize else { continue }
            data.append(contentsOf: chunk)
            chunk.removeAll(keepingCapacity: true)
            if data.count > limit { throw DocsFetchError.tooLarge }
        }
        data.append(contentsOf: chunk)
        if data.count > limit { throw DocsFetchError.tooLarge }
        return data
    }
}
