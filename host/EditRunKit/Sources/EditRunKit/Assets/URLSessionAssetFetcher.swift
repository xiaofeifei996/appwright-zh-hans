import Foundation

/// The real `AssetFetching`: one private session per request with no cookies, credentials or cache. Redirects are
/// never followed here (the 3xx reaches the downloader so every hop is re-checked), the body is streamed as it
/// arrives, and the peer address comes from the transaction metrics.
public final class URLSessionAssetFetcher: AssetFetching, @unchecked Sendable {
    public static let userAgent = "Appwright/1 (+https://github.com/blackpaw-studio/appwright)"
    public static let timeout: TimeInterval = 60
    public static let anyType = "*/*"

    public static func makeConfiguration(timeout: TimeInterval = timeout) -> URLSessionConfiguration {
        let configuration = URLSessionTransport.makeConfiguration()
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    public static func makeRequest(_ url: URL, timeout: TimeInterval = timeout, accept: String = anyType) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    static func address(from text: String?) -> IPAddress? {
        guard let text else { return nil }
        return IPAddress.parseLiteral(String(text.prefix { $0 != "%" }))
    }

    private let timeout: TimeInterval
    private let accept: String
    private let configure: @Sendable (URLSessionConfiguration) -> Void

    /// `timeout` bounds each request and the whole transfer; `accept` is the Accept header. `configure` adjusts the
    /// session configuration (tests install a stub protocol).
    public init(timeout: TimeInterval = URLSessionAssetFetcher.timeout, accept: String = URLSessionAssetFetcher.anyType,
                configure: @escaping @Sendable (URLSessionConfiguration) -> Void = { _ in }) {
        self.timeout = timeout; self.accept = accept; self.configure = configure
    }

    public func get(_ url: URL) async throws -> AssetHop { try await get(url, maxBytes: Int.max) }

    public func get(_ url: URL, maxBytes: Int) async throws -> AssetHop { try await get(url, maxBytes: maxBytes, headers: [:]) }

    public func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop {
        let delegate = HopDelegate(maxBytes: maxBytes)
        let configuration = Self.makeConfiguration(timeout: timeout)
        configure(configuration)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = Self.makeRequest(url, timeout: timeout, accept: accept)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class HopDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var hop: CheckedContinuation<AssetHop, Error>?
        private var body: AsyncThrowingStream<Data, Error>.Continuation?
        private var remote: IPAddress?
        private let maxBytes: Int
        private var received = 0

        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<AssetHop, Error>) {
            lock.withLock { hop = continuation }
            task.resume()
        }

        private func takeHop() -> CheckedContinuation<AssetHop, Error>? {
            lock.withLock { defer { hop = nil }; return hop }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, let continuation = takeHop() else {
                takeHop()?.resume(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                continuation.resume(returning: .redirect(status: http.statusCode, location: location))
                completionHandler(.cancel)
                return
            }
            let length = http.expectedContentLength >= 0 ? Int(clamping: http.expectedContentLength) : nil
            // The closure below holds `self` strongly on purpose: the session releases its delegate once it is
            // invalidated, and the downloader reads the peer after the body ends. A weak capture lost the peer.
            let stream = AsyncThrowingStream<Data, Error> { body in
                self.lock.withLock { self.body = body }
                body.onTermination = { _ in dataTask.cancel() }
            }
            continuation.resume(returning: .body(status: http.statusCode, contentLength: length,
                                                 contentType: http.value(forHTTPHeaderField: "Content-Type"), chunks: stream,
                                                 remoteAddress: { self.lock.withLock { self.remote } }))
            completionHandler(.allow)
        }

        /// The stream is unbounded, so the cap is enforced here. The delegate may be handed a large coalesced buffer, so the
        /// chunk that crosses `maxBytes` is trimmed to exactly one byte past it: the reader's own cap check then refuses the
        /// body, at most `maxBytes + 1` bytes ever sit in memory, and the transfer is cancelled with the stream failed.
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let (body, chunk, over): (AsyncThrowingStream<Data, Error>.Continuation?, Data, Bool) = lock.withLock {
                guard let body = self.body else { return (nil, data, false) }
                let allowed = max(0, maxBytes - received) + 1
                received += min(data.count, allowed)
                guard data.count >= allowed else { return (body, data, false) }
                self.body = nil
                return (body, data.prefix(allowed), true)
            }
            _ = body?.yield(chunk)
            if over {
                body?.finish(throwing: URLError(.dataLengthExceedsMaximum))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let address = metrics.transactionMetrics.last?.remoteAddress
            lock.withLock { remote = URLSessionAssetFetcher.address(from: address) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let pending = takeHop() {
                // A redirect we cancelled ourselves has already resumed above; anything here failed before a response.
                pending.resume(throwing: error ?? URLError(.badServerResponse))
                return
            }
            let finish = lock.withLock { defer { body = nil }; return body }
            if let error { finish?.finish(throwing: error) } else { finish?.finish() }
        }
    }
}
