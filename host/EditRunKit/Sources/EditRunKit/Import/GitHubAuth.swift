import Foundation

/// The headers a GitHub import sends. The token goes only to `https://api.github.com` on the default port, decided per
/// hop, so a redirect to codeload (or anywhere else) never carries it.
public enum GitHubAuth {
    public static let apiHost = "api.github.com"
    public static let apiVersion = "2022-11-28"
    public static let jsonAccept = "application/vnd.github+json"
    /// Makes `GET /repos/{o}/{r}/commits/{ref}` answer with the bare SHA.
    public static let shaAccept = "application/vnd.github.sha"

    public static func headers(token: String?, accept: String = jsonAccept) -> GuardedFetch.Headers {
        let token = token.flatMap { isWellFormed($0) ? $0 : nil }
        return { url in
            guard isAPI(url) else { return [:] }
            var headers = ["Accept": accept, "X-GitHub-Api-Version": apiVersion]
            if let token { headers["Authorization"] = "Bearer \(token)" }
            return headers
        }
    }

    static func isAPI(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == apiHost && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }

    /// Printable ASCII with no spaces, so a pasted token can't add a header line.
    static func isWellFormed(_ token: String) -> Bool {
        !token.isEmpty && token.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}
