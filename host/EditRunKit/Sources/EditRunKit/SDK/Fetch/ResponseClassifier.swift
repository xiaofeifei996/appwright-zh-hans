import Foundation

/// The parts of an HTTP response the classifier looks at. Never Set-Cookie.
struct ResponseInfo: Equatable, Sendable {
    let status: Int
    let contentRange: String?
    let location: URL?
    let contentType: String?

    init(status: Int, contentRange: String?, location: URL?, contentType: String?) {
        self.status = status; self.contentRange = contentRange; self.location = location; self.contentType = contentType
    }

    init(_ response: HTTPURLResponse) {
        let location = response.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: response.url)?.absoluteURL }
        self.init(status: response.statusCode, contentRange: response.value(forHTTPHeaderField: "Content-Range"),
                  location: location, contentType: response.value(forHTTPHeaderField: "Content-Type"))
    }
}

/// Maps Apple CDN responses to download errors. The rules for sign-in and agreement pages are
/// inferred (see the plan's risks); real responses get captured during device testing.
enum ResponseClassifier {
    static let agreementPage = URL(string: "https://developer.apple.com/account/")!
    private static let signInHosts = ["idmsa.apple.com", "appleid.apple.com"]
    private static let offlineCodes: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                                                           .cannotFindHost, .cannotConnectToHost, .dataNotAllowed,
                                                           .internationalRoamingOff, .dnsLookupFailed]

    /// Nil when the response is the requested byte range.
    static func classify(_ info: ResponseInfo, requested: Range<Int>) -> SDKDownloadError? {
        if info.contentType?.lowercased().hasPrefix("text/html") == true { return .agreementRequired(agreementPage) }
        switch info.status {
        case 206:
            return info.contentRange.flatMap(parseContentRange) == requested ? nil : .unexpectedResponse(206)
        case 200: return .rangeUnsupported
        case 401, 403: return .sessionExpired
        case 300..<400: return classifyRedirect(info.location)
        case 429, 500..<600: return .server(info.status)
        default: return .unexpectedResponse(info.status)
        }
    }

    static func classify(_ error: Error) -> SDKDownloadError {
        if let known = error as? SDKDownloadError { return known }
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .corruptDownload }
        if urlError.code == .cancelled { return .cancelled }
        return offlineCodes.contains(urlError.code) ? .offline : .unexpectedResponse(0)
    }

    private static func classifyRedirect(_ location: URL?) -> SDKDownloadError {
        guard let location else { return .sessionExpired }
        if isAgreementPage(location) { return .agreementRequired(withoutQuery(location)) }
        return isSignInPage(location) ? .sessionExpired : .unexpectedResponse(302)
    }

    static func isAgreementPage(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains("terms") || path.contains("agree")
    }

    static func isSignInPage(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        if let host = url.host?.lowercased(), signInHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        return path.contains("/account") || path.contains("signin") || path.contains("login")
    }

    /// "bytes a-b/total" as a..<b+1.
    static func parseContentRange(_ header: String) -> Range<Int>? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("bytes ") else { return nil }
        let spec = trimmed.dropFirst(6).split(separator: "/").first ?? ""
        let bounds = spec.split(separator: "-")
        guard bounds.count == 2, let lo = Int(bounds[0]), let hi = Int(bounds[1]), lo <= hi else { return nil }
        return lo..<(hi + 1)
    }

    private static func withoutQuery(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.query = nil
        parts?.fragment = nil
        return parts?.url ?? agreementPage
    }
}
