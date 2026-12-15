import Foundation

/// Why a page couldn't be read. The message goes to the model, so it names the reason and never echoes a response body.
public enum WebReadError: Error, Equatable, Sendable {
    case invalidURL
    case notHTTPS
    case hasCredentials
    case noHost
    case blockedHost(String)
    case unverifiedPeer(String)
    case unresolvable(String)
    case tooManyRedirects
    case badRedirect
    case httpStatus(Int)
    case unsupportedType(String)
    case tooLarge
    case timedOut
    case tooComplex
    case transport(String)

    public init(_ error: AssetDownloadError) {
        switch error {
        case .notHTTPS: self = .notHTTPS
        case .hasCredentials: self = .hasCredentials
        case .noHost: self = .noHost
        case .blockedHost(let host): self = .blockedHost(host)
        case .unverifiedPeer(let host): self = .unverifiedPeer(host)
        case .unresolvable(let host): self = .unresolvable(host)
        case .tooManyRedirects: self = .tooManyRedirects
        case .badRedirect: self = .badRedirect
        case .httpStatus(let status): self = .httpStatus(status)
        case .timedOut: self = .timedOut
        case .transport(let detail): self = .transport(detail)
        case .tooLarge, .projectFull, .contentMismatch, .invalidName: self = .transport("the response was refused")
        }
    }

    public var message: String {
        switch self {
        case .tooComplex: "This page is too complex to read. Try another source."
        case .invalidURL: "Can't read that page: the URL isn't valid."
        case .notHTTPS: "Can't read that page: only https URLs are allowed."
        case .hasCredentials: "Can't read that page: the URL contains a user name or password."
        case .noHost: "Can't read that page: the URL has no host."
        case .blockedHost(let host): "Can't read that page: \(host) is a private or local address."
        case .unverifiedPeer(let host): "Can't read that page: couldn't verify which server \(host) connected to."
        case .unresolvable(let host): "Can't read that page: \(host) couldn't be resolved."
        case .tooManyRedirects: "Can't read that page: too many redirects (at most \(WebPageFetcher.maxRedirects))."
        case .badRedirect: "Can't read that page: the server sent an invalid redirect."
        case .httpStatus(let status): "Can't read that page: the server answered HTTP \(status)."
        case .unsupportedType(let type): "Can't read that page: it is \(type), and only HTML, plain text, Markdown and JSON can be read."
        case .tooLarge: "Can't read that page: it is over 2 MB."
        case .timedOut: "Can't read that page: it took longer than 15 seconds."
        case .transport(let detail): "Can't read that page: \(detail)"
        }
    }
}
