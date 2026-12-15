import Foundation

/// One response from the network. The fetcher never follows redirects itself, so every hop passes the URL guard.
public enum AssetHop: Sendable {
    case redirect(status: Int, location: String)
    /// `chunks` ends when the body does; `remoteAddress` is the peer the bytes came from, when the platform says.
    /// `contentType` is the raw Content-Type header, when there is one.
    case body(status: Int, contentLength: Int?, contentType: String? = nil, chunks: AsyncThrowingStream<Data, Error>,
              remoteAddress: @Sendable () -> IPAddress?)
}

/// Fetches a URL by hand-following redirects so every hop passes `AssetURLGuard` before a connection is made.
enum GuardedHops {
    /// Fetches `start`, following at most `maxRedirects` redirects and re-checking every URL first. Returns the URL
    /// that answered and its body hop.
    /// `headers` is evaluated for each hop's URL, so a credential can be limited to one host and never follows a redirect.
    static func follow(_ start: URL, maxBytes: Int, fetcher: any AssetFetching, resolver: any HostResolving,
                       maxRedirects: Int = AssetLimits.maxRedirects,
                       headers: @Sendable (URL) -> [String: String] = { _ in [:] }) async throws -> (URL, AssetHop) {
        var url = start
        var redirects = 0
        while true {
            if case .failure(let error) = await AssetURLGuard.check(url, resolver: resolver) { throw error }
            let hop = try await fetcher.get(url, maxBytes: maxBytes, headers: headers(url))
            guard case .redirect(_, let location) = hop else { return (url, hop) }
            guard redirects < maxRedirects else { throw AssetDownloadError.tooManyRedirects }
            redirects += 1
            guard let next = URL(string: location, relativeTo: url)?.absoluteURL else { throw AssetDownloadError.badRedirect }
            url = next
        }
    }
}

public protocol AssetFetching: Sendable {
    func get(_ url: URL) async throws -> AssetHop
    /// Like `get`, for a caller that will refuse a body over `maxBytes`: a fetcher that streams over a real connection
    /// stops reading once more than that has arrived, so a fast sender can't fill memory ahead of the reader.
    func get(_ url: URL, maxBytes: Int) async throws -> AssetHop
    /// Like `get(_:maxBytes:)`, adding `headers` to this one request. Fetchers that send no extra headers ignore them.
    func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop
}

extension AssetFetching {
    public func get(_ url: URL, maxBytes: Int) async throws -> AssetHop { try await get(url) }
    public func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop { try await get(url, maxBytes: maxBytes) }
}

public enum AssetDownloadResult: Equatable, Sendable {
    case downloaded(name: String, bytes: Int, host: String)
    case failed(String)
}

public protocol AssetDownloading: Sendable {
    /// `name` is an asset path. `executableName` is the app's executable, which no top-level asset may share.
    func download(url: String, name: String, into store: ProjectAssetStore, swiftFiles: [String],
                  executableName: String?) async -> AssetDownloadResult
}

extension AssetDownloading {
    public func download(url: String, name: String, into store: ProjectAssetStore, swiftFiles: [String]) async -> AssetDownloadResult {
        await download(url: url, name: name, into: store, swiftFiles: swiftFiles, executableName: nil)
    }
}

/// Download policy: URL checks on every hop, size caps, a content check and a timeout, over an injected fetcher. A
/// failed, aborted or cancelled download never leaves a file in `Assets/` or `.tmp/`.
public struct AssetDownloader: AssetDownloading {
    public static let defaultTimeout: Duration = .seconds(60)

    private let fetcher: any AssetFetching
    private let resolver: any HostResolving
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(fetcher: any AssetFetching, resolver: any HostResolving, timeout: Duration = AssetDownloader.defaultTimeout,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetcher = fetcher; self.resolver = resolver; self.timeout = timeout; self.sleep = sleep
    }

    public func download(url: String, name: String, into store: ProjectAssetStore, swiftFiles: [String],
                         executableName: String?) async -> AssetDownloadResult {
        let existing = store.list()
        let validated: AssetName.Validated
        switch AssetPath.validate(name, existingFiles: existing.map(\.name), existingFolders: store.folders(), swiftFiles: swiftFiles,
                                  executableName: executableName) {
        case .failure(let error): return .failed(error.message)
        case .success(let ok): validated = ok
        }
        guard let start = URL(string: url) else { return .failed("Download blocked: the URL isn't valid.") }
        let replaced = existing.first { $0.name == validated.name }?.bytes ?? 0
        let remaining = max(0, AssetLimits.projectBytes - (store.totalBytes() - replaced))

        enum Raced { case finished(AssetDownloadResult), timedOut }
        return await withTaskGroup(of: Raced.self) { group in
            group.addTask {
                .finished(await self.fetch(start, as: validated.name, remaining: remaining, into: store))
            }
            group.addTask {
                do { try await self.sleep(self.timeout) } catch {}
                return .timedOut
            }
            let first = await group.next()
            group.cancelAll()
            // The cancelled fetch cleans up after itself; wait for it so nothing is left behind on return.
            while await group.next() != nil {}
            switch first {
            case .finished(let result): return result
            default: return .failed(AssetDownloadError.timedOut.message)
            }
        }
    }

    // MARK: Fetching

    private func fetch(_ start: URL, as name: String, remaining: Int, into store: ProjectAssetStore) async -> AssetDownloadResult {
        var temp: URL?
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        do {
            let limit = min(AssetLimits.downloadBytes, remaining)
            let (hopURL, hop) = try await GuardedHops.follow(start, maxBytes: limit, fetcher: fetcher, resolver: resolver)
            guard case .body(let status, let contentLength, _, let chunks, let remoteAddress) = hop else { throw AssetDownloadError.badRedirect }
            guard status == 200 else { throw AssetDownloadError.httpStatus(status) }

            let overLimit: AssetDownloadError = remaining < AssetLimits.downloadBytes ? .projectFull : .tooLarge(name: name)
            if let contentLength, contentLength > limit { throw overLimit }

            let file = try store.makeTempFile()
            temp = file
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var total = 0
            var prefix = Data()
            for try await chunk in chunks {
                total += chunk.count
                if total > limit { throw overLimit }
                if prefix.count < MagicBytes.prefixLength { prefix.append(chunk.prefix(MagicBytes.prefixLength - prefix.count)) }
                try handle.write(contentsOf: chunk)
            }
            // A cancelled stream ends quietly; without this check a timed-out download would be committed.
            try Task.checkCancellation()
            try handle.close()

            let host = hopURL.host ?? ""
            // Fail closed: a peer the platform didn't report, or reported in a form we can't parse, is not verified.
            guard let address = remoteAddress() else { throw AssetDownloadError.unverifiedPeer(host) }
            if address.isBlocked { throw AssetDownloadError.blockedHost(host) }
            let ext = AssetName.fileExtension(of: name)
            guard MagicBytes.matches(extension: ext, prefix: prefix) else {
                throw AssetDownloadError.contentMismatch(name: name, expected: MagicBytes.expectation(extension: ext))
            }
            try store.commit(temp: file, as: name)
            temp = nil
            return .downloaded(name: name, bytes: total, host: host)
        } catch let error as AssetDownloadError {
            return .failed(error.message)
        } catch is CancellationError {
            return .failed("Download cancelled.")
        } catch {
            return .failed(AssetDownloadError.transport(error.localizedDescription).message)
        }
    }
}
