import Foundation

/// `owner/repo` on GitHub, lowercased (GitHub treats both parts case-insensitively).
public struct PackageIdentity: Hashable, Sendable, CustomStringConvertible {
    public let owner: String
    public let repo: String

    public init(owner: String, repo: String) { self.owner = owner.lowercased(); self.repo = repo.lowercased() }

    public var id: String { "\(owner)/\(repo)" }

    /// Owner and repo are single path components of letters, digits, `.`, `_` and `-` (never `.` or `..`): the only names
    /// the source cache will build a directory from.
    public var isSafeName: Bool { Self.isSafeComponent(owner) && Self.isSafeComponent(repo) }

    static func isSafeComponent(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".." && text.utf8.count <= 100
            && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }
    public var canonicalURL: String { "https://github.com/\(owner)/\(repo)" }
    public var description: String { id }
}

public struct PackageTag: Equatable, Hashable, Sendable {
    public let name: String
    public let version: SemanticVersion
    public let commit: String?

    public init(name: String, version: SemanticVersion, commit: String?) { self.name = name; self.version = version; self.commit = commit }
}

public enum PackageSourceError: Error, Equatable, Sendable {
    case notGitHub(String)
    case noReleases(PackageIdentity)
    case notFound(PackageIdentity)
    case rateLimited
    case tooLarge
    case timedOut
    case badResponse
    case network(String)
    case cancelled
    /// A name that isn't a plain owner, repo or release tag, so it can't be used as a cache folder.
    case unsafeName(String)

    public var message: String {
        switch self {
        case .notGitHub(let text):
            "Only GitHub packages work: use a URL like https://github.com/<owner>/<repo> (got \"\(text.prefix(80))\")."
        case .noReleases(let id): "\(id) has no release tags like 1.2.3, so there is no version to use."
        case .notFound(let id): "Couldn't find \(id) on GitHub (is the repository public, and the tag real?)."
        case .rateLimited: "GitHub's anonymous rate limit was hit (60 requests an hour). Try again later."
        case .tooLarge: "The package is too large (limit 25 MB compressed)."
        case .timedOut: "GitHub took too long to answer."
        case .badResponse: "GitHub's answer wasn't what was expected."
        case .network(let detail): "Couldn't reach GitHub: \(detail)"
        case .cancelled: "Cancelled."
        case .unsafeName(let text): "\"\(text.prefix(60))\" isn't a valid package owner, name or version."
        }
    }
}

/// Where package versions and sources come from.
public protocol PackageSource: Sendable {
    /// Release tags (plain semver only), with their commits when known.
    func tags(of identity: PackageIdentity) async throws -> [PackageTag]
    /// Downloads the source archive of `tag` to `file`.
    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws
}

public enum PackageURL {
    /// Accepts `https://github.com/<owner>/<repo>[.git][/]` and nothing else.
    public static func normalize(_ text: String) throws -> PackageIdentity {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad = PackageSourceError.notGitHub(trimmed)
        guard let c = URLComponents(string: trimmed), c.scheme?.lowercased() == "https", c.host?.lowercased() == "github.com",
              c.user == nil, c.password == nil, c.port == nil, c.query == nil, c.fragment == nil,
              !trimmed.contains("%") else { throw bad }
        var parts = c.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.first == "" else { throw bad }
        parts.removeFirst()
        if parts.last == "" { parts.removeLast() }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { throw bad }
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
        guard isOwner(parts[0]), isRepo(repo) else { throw bad }
        return PackageIdentity(owner: parts[0], repo: repo)
    }

    static func isOwner(_ s: String) -> Bool {
        s.count <= 39 && !s.hasPrefix("-") && !s.hasSuffix("-") && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    static func isRepo(_ s: String) -> Bool {
        s.count <= 100 && s != "." && s != ".." && !s.lowercased().hasSuffix(".git")
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }
}
