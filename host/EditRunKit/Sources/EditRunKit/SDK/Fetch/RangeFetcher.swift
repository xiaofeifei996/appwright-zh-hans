import Foundation

/// Runs Range requests, `concurrency` at a time. Each response streams through the pbzx
/// decoder and the cpio extractor into the sink, so a request holds one small buffer, never
/// a whole chunk. Progress reports compressed bytes as they arrive.
///
/// A request that fails with a transient error (offline, a 5xx or 429) is retried after each
/// of the policy's delays. `resume` says what's left of it, from the journal; it returns nil
/// when nothing is.
struct RangeFetcher: Sendable {
    let transport: any RangeTransport
    let url: URL
    var concurrency = 4
    var window = Int.max
    var retry = RetryPolicy(delays: [])

    func fetch(_ requests: [RangeRequest], index: SDKIndex, cookie: AppleDownloadCookie,
               sink: @escaping @Sendable () -> EntrySink, progress: @escaping @Sendable (Int) -> Void,
               resume: @escaping @Sendable (RangeRequest) -> RangeRequest? = { $0 },
               requestDone: @escaping @Sendable (RangeRequest) -> Void = { _ in }) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func addNext() {
                guard next < requests.count else { return }
                let request = requests[next]
                next += 1
                group.addTask {
                    try await runRetrying(request, index: index, cookie: cookie, sink: sink, progress: progress, resume: resume)
                    requestDone(request)
                }
            }
            for _ in 0..<max(concurrency, 1) { addNext() }
            while try await group.next() != nil { addNext() }
        }
    }

    private func runRetrying(_ request: RangeRequest, index: SDKIndex, cookie: AppleDownloadCookie,
                             sink: @Sendable () -> EntrySink, progress: @escaping @Sendable (Int) -> Void,
                             resume: @Sendable (RangeRequest) -> RangeRequest?) async throws {
        var current = request
        for attempt in 0...retry.delays.count {
            let received = Counter()
            do {
                try await run(current, index: index, cookie: cookie, sink: sink(), progress: { received.add($0); progress($0) })
                return
            } catch let error as SDKDownloadError where error.isTransient && attempt < retry.delays.count {
                try await retry.sleep(retry.delays[attempt])
                guard let next = resume(current) else { return }
                // Bytes from the failed attempt that the next one fetches again don't count twice.
                progress(-max(current.byteRange.lowerBound + received.value - next.byteRange.lowerBound, 0))
                current = next
            }
        }
    }

    /// Fetches one request as consecutive ranges of at most `window` bytes into one decoder,
    /// so URLSession never holds more than a window of a run ahead of the decoder.
    private func run(_ request: RangeRequest, index: SDKIndex, cookie: AppleDownloadCookie, sink: EntrySink,
                     progress: @Sendable (Int) -> Void) async throws {
        let decoder = PBZXRunDecoder(chunks: request.chunks)
        let extractor = CPIOExtractor(index: index, files: request.files, sink: sink)
        var start = request.byteRange.lowerBound
        do {
            while start < request.byteRange.upperBound {
                try Task.checkCancellation()
                let range = start..<(request.byteRange.upperBound - start > window ? start + window : request.byteRange.upperBound)
                try await stream(range, cookie: cookie) { piece in
                    try piece.withUnsafeBytes { bytes in
                        try decoder.feed(bytes) { event in
                            if case let .data(offset, data) = event { try extractor.consume(offset: offset, bytes: data) }
                        }
                    }
                    progress(piece.count)
                }
                start = range.upperBound
            }
            try decoder.finish()
            try extractor.finish()
        } catch {
            extractor.abort()
            throw Self.downloadError(error)
        }
    }

    /// One HTTP Range request, its body handed over piece by piece.
    private func stream(_ range: Range<Int>, cookie: AppleDownloadCookie, piece: (Data) throws -> Void) async throws {
        let response: RangeResponse
        do {
            response = try await transport.bytes(url: url, range: range, cookie: cookie)
        } catch {
            throw ResponseClassifier.classify(error)
        }
        if let failure = ResponseClassifier.classify(response.info, requested: range) {
            response.cancel()
            throw failure
        }
        do {
            for try await data in response.body { try piece(data) }
        } catch {
            response.cancel()
            throw error
        }
    }

    static func downloadError(_ error: Error) -> SDKDownloadError {
        switch error {
        case let staging as StagingError:
            if case let .checksumMismatch(path) = staging { return .checksumMismatch(path) }
            if case .io = staging { return .writeFailed }
            return .corruptDownload
        case is PBZXRunDecoder.Failure, is CPIOExtractor.Failure: return .corruptDownload
        default: return ResponseClassifier.classify(error)
        }
    }
}

/// Bytes received by one attempt (written by its own task, read after it fails).
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return total }
    func add(_ bytes: Int) { lock.lock(); total += bytes; lock.unlock() }
}
