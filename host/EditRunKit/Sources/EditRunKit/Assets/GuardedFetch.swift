import Foundation

public enum GuardedFetchError: Error, Equatable, Sendable {
    /// The URL guard or peer check refused a hop.
    case blocked(AssetDownloadError)
    case status(Int)
    case tooLarge
    case timedOut
    case cancelled
    case transport(String)
}

/// Guarded HTTPS GETs for callers that aren't asset downloads: every redirect hop passes `AssetURLGuard`, the peer
/// address must be public, bodies are capped as they stream, and the whole fetch has a timeout. The fetcher and
/// resolver are injected.
public struct GuardedFetch: Sendable {
    public static let defaultTimeout: Duration = .seconds(60)

    private let fetcher: any AssetFetching
    private let resolver: any HostResolving
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(fetcher: any AssetFetching, resolver: any HostResolving, timeout: Duration = GuardedFetch.defaultTimeout,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetcher = fetcher; self.resolver = resolver; self.timeout = timeout; self.sleep = sleep
    }

    /// Extra request headers, evaluated for each hop's URL.
    public typealias Headers = @Sendable (URL) -> [String: String]

    /// The body of `url`, at most `maxBytes`.
    public func data(_ url: URL, maxBytes: Int, headers: @escaping Headers = { _ in [:] }) async throws -> Data {
        let box = DataBox()
        try await stream(url, maxBytes: maxBytes, headers: headers) { box.append($0) }
        return box.data
    }

    /// Streams the body of `url` into `file`, at most `maxBytes`. A failed, refused or cancelled fetch leaves no file.
    public func download(_ url: URL, maxBytes: Int, to file: URL, headers: @escaping Headers = { _ in [:] }) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: file)
        guard fm.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
            throw GuardedFetchError.transport("couldn't create a temporary file")
        }
        do {
            defer { try? handle.close() }
            try await stream(url, maxBytes: maxBytes, headers: headers) { try? handle.write(contentsOf: $0) }
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
    }

    // MARK: Fetching

    private func stream(_ url: URL, maxBytes: Int, headers: @escaping Headers, sink: @escaping @Sendable (Data) -> Void) async throws {
        enum Raced { case finished(Result<Void, GuardedFetchError>), timedOut }
        let raced: Raced = await withTaskGroup(of: Raced.self) { group in
            group.addTask { .finished(await Result { try await self.fetch(url, maxBytes: maxBytes, headers: headers, sink: sink) }.mapError(Self.classify)) }
            group.addTask {
                do { try await self.sleep(self.timeout) } catch {}
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            while await group.next() != nil {}
            return first
        }
        switch raced {
        case .timedOut: throw GuardedFetchError.timedOut
        case .finished(.failure(let error)): throw error
        case .finished(.success): return
        }
    }

    private static func classify(_ error: any Error) -> GuardedFetchError {
        if let e = error as? GuardedFetchError { return e }
        if let e = error as? AssetDownloadError { return .blocked(e) }
        if error is CancellationError { return .cancelled }
        return .transport(error.localizedDescription)
    }

    private func fetch(_ start: URL, maxBytes: Int, headers: Headers, sink: @Sendable (Data) -> Void) async throws {
        let (hopURL, hop) = try await GuardedHops.follow(start, maxBytes: maxBytes, fetcher: fetcher, resolver: resolver,
                                                         headers: headers)
        guard case .body(let status, let contentLength, _, let chunks, let remoteAddress) = hop else { throw AssetDownloadError.badRedirect }
        guard status == 200 else { throw GuardedFetchError.status(status) }
        if let contentLength, contentLength > maxBytes { throw GuardedFetchError.tooLarge }
        var total = 0
        for try await chunk in chunks {
            total += chunk.count
            if total > maxBytes { throw GuardedFetchError.tooLarge }
            sink(chunk)
        }
        // A cancelled stream ends quietly; without this a timed-out fetch would look complete.
        try Task.checkCancellation()
        let host = hopURL.host ?? ""
        guard let address = remoteAddress() else { throw AssetDownloadError.unverifiedPeer(host) }
        if address.isBlocked { throw AssetDownloadError.blockedHost(host) }
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        func append(_ chunk: Data) { lock.lock(); bytes.append(chunk); lock.unlock() }
        var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
    }
}
