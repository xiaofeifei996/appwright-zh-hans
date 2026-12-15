import Foundation

/// A Range response: its status line and headers of interest, and the body as it arrives.
struct RangeResponse: Sendable {
    let info: ResponseInfo
    let body: AsyncThrowingStream<Data, Error>
    /// Stops the transfer; call it when abandoning the body early.
    var cancel: @Sendable () -> Void = {}
}

protocol RangeTransport: Sendable {
    func bytes(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) async throws -> RangeResponse
}

/// Where Apple's download session cookie may go: one scheme and one host, matched exactly.
public struct CookieScope: Sendable, Equatable {
    let scheme: String
    let host: String

    /// Production: HTTPS to Apple's download host only.
    public static let appleDownloads = CookieScope(scheme: "https", host: "download.developer.apple.com")

    init(scheme: String, host: String) { self.scheme = scheme.lowercased(); self.host = host.lowercased() }

    /// A local test or E2E server: the scheme and host of `origin`.
    public init(origin: URL) { self.init(scheme: origin.scheme ?? "", host: origin.host ?? "") }

    func allows(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == scheme && url?.host?.lowercased() == host
    }
}

/// Which redirects a download may follow: https hops within apple.com that aren't sign-in or
/// agreement pages. Everything else stops, so the classifier sees the 3xx. The cookie goes on
/// only where `cookieScope` allows it.
enum RedirectPolicy {
    static func follow(_ request: URLRequest, origin: URL, cookieScope: CookieScope) -> URLRequest? {
        guard let url = request.url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              host == "apple.com" || host.hasSuffix(".apple.com"),
              !ResponseClassifier.isSignInPage(url), !ResponseClassifier.isAgreementPage(url) else { return nil }
        var next = request
        if !cookieScope.allows(url) { next.setValue(nil, forHTTPHeaderField: "Cookie") }
        return next
    }
}

/// Range requests over an ephemeral URLSession that stores no cookies, credentials or cache.
/// The cookie goes only into the request's own Cookie header.
struct URLSessionRangeTransport: RangeTransport {
    private let session: URLSession
    private let cookieScope: CookieScope

    init(configure: (URLSessionConfiguration) -> Void = { _ in }, cookieScope: CookieScope = .appleDownloads) {
        self.cookieScope = cookieScope
        let config = Self.makeConfiguration()
        configure(config)
        session = URLSession(configuration: config)
    }

    static func makeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 4  // the fetcher limits requests further
        return config
    }

    static func makeRequest(url: URL, range: Range<Int>, cookie: AppleDownloadCookie, scope: CookieScope) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if scope.allows(url) { request.setValue(cookie.headerValue, forHTTPHeaderField: "Cookie") }
        return request
    }

    func bytes(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) async throws -> RangeResponse {
        let handler = RangeTaskHandler(origin: url, cookieScope: cookieScope)
        let task = session.dataTask(with: Self.makeRequest(url: url, range: range, cookie: cookie, scope: cookieScope))
        task.delegate = handler
        let info = try await handler.start(task)
        return RangeResponse(info: info, body: AsyncThrowingStream(unfolding: { try await handler.next() }),
                             cancel: { task.cancel() })
    }
}
