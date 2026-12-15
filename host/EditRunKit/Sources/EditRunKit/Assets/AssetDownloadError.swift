import Foundation

/// Why a download or asset write was refused. The message goes to the model, so it names the reason and never
/// echoes a response body.
public enum AssetDownloadError: Error, Equatable, Sendable {
    case notHTTPS
    case hasCredentials
    case noHost
    case blockedHost(String)
    /// The connection's remote address was missing or unreadable, so it couldn't be checked against the blocklist.
    case unverifiedPeer(String)
    case unresolvable(String)
    case tooManyRedirects
    case badRedirect
    case httpStatus(Int)
    case tooLarge(name: String)
    case projectFull
    case contentMismatch(name: String, expected: String)
    case timedOut
    case transport(String)
    case invalidName(String)

    public var message: String {
        switch self {
        case .notHTTPS: "Download blocked: only https URLs are allowed."
        case .hasCredentials: "Download blocked: the URL contains a user name or password."
        case .noHost: "Download blocked: the URL has no host."
        case .blockedHost(let host): "Download blocked: \(host) resolves to a private address."
        case .unverifiedPeer(let host): "Download blocked: couldn't verify which server \(host) connected to."
        case .unresolvable(let host): "Download failed: \(host) couldn't be resolved."
        case .tooManyRedirects: "Download failed: too many redirects (at most \(AssetLimits.maxRedirects))."
        case .badRedirect: "Download failed: the server sent an invalid redirect."
        case .httpStatus(let status): "Download failed: the server answered HTTP \(status)."
        case .tooLarge(let name): "\(name) is over 10 MB."
        case .projectFull: "The project's assets would pass 50 MB."
        case .contentMismatch(let name, let expected): "\(name) doesn't look like \(expected)."
        case .timedOut: "Download failed: it took longer than 60 seconds."
        case .transport(let detail): "Download failed: \(detail)"
        case .invalidName(let message): message
        }
    }
}
