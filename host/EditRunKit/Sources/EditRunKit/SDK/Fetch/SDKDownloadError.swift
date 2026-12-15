import Foundation

/// What can go wrong getting the SDK, in user terms. Cases never carry request or response
/// headers, cookies or signed URLs.
public enum SDKDownloadError: Error, Equatable, Sendable {
    /// Apple rejected the session (401/403 or a redirect to sign-in): sign in again.
    case sessionExpired
    /// Apple wants the developer agreement accepted first; the URL is the page to open.
    case agreementRequired(URL)
    case offline
    case insufficientStorage(needed: Int, available: Int)
    /// A file didn't match its pinned hash.
    case checksumMismatch(String)
    /// The server sent the whole file instead of the requested range.
    case rangeUnsupported
    case server(Int)
    case unexpectedResponse(Int)
    /// The archive bytes didn't decode as the index describes.
    case corruptDownload
    /// The SDK index couldn't be loaded or didn't match its pin.
    case indexUnavailable
    /// The index is a newer format than this app reads.
    case updateRequired
    /// Writing a file to storage failed.
    case writeFailed
    case cancelled

    /// Worth retrying after a pause: the network or Apple's servers, not the session or data.
    var isTransient: Bool {
        switch self {
        case .offline, .server: true
        default: false
        }
    }

    public var message: String { SDKProblem.download(self).message }
}

extension SDKDownloadError: LocalizedError {
    public var errorDescription: String? { message }
}
