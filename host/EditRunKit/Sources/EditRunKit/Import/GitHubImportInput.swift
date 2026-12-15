import Foundation

public struct GitHubImportInputError: Error, Equatable, LocalizedError {
    public let text: String
    public var errorDescription: String? {
        "“\(text)” isn't a GitHub repo. Enter owner/repo or a github.com link, optionally to a branch and folder."
    }
}

/// What the GitHub import field accepts: `owner/repo`, `github.com/owner/repo[.git]` (with or without `https://` and
/// `www.`), optionally followed by `/tree/<ref and subdir…>`. A query or fragment is ignored. The ref and subdir are split later, by asking GitHub
/// which leading segments name a commit, because branch names can contain `/`.
public struct GitHubImportInput: Equatable, Sendable {
    public let owner: String
    public let repo: String
    /// The percent-decoded segments after `/tree/`; empty for the default branch.
    public let treeSegments: [String]

    public init(owner: String, repo: String, treeSegments: [String] = []) {
        self.owner = owner
        self.repo = repo
        self.treeSegments = treeSegments
    }

    public var repoID: String { "\(owner)/\(repo)" }

    private static let hosts: Set<String> = ["github.com", "www.github.com"]

    public static func parse(_ raw: String) -> Result<GitHubImportInput, GitHubImportInputError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let failure = GitHubImportInputError(text: trimmed)
        // A copied link may carry `?tab=…` or `#readme`; neither names a repo, ref or folder.
        let text = String(trimmed.prefix { $0 != "?" && $0 != "#" })
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), let path = path(of: text) else { return .failure(failure) }
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        guard parts.count == 2 || (parts.count >= 4 && parts[2] == "tree") else { return .failure(failure) }
        let owner = parts[0]
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
        guard PackageURL.isOwner(owner), !owner.isEmpty, PackageURL.isRepo(repo), !repo.isEmpty else { return .failure(failure) }
        var tree: [String] = []
        for segment in parts.dropFirst(3) {
            guard let decoded = segment.removingPercentEncoding, isSafeSegment(decoded) else { return .failure(failure) }
            tree.append(decoded)
        }
        return .success(GitHubImportInput(owner: owner, repo: repo, treeSegments: tree))
    }

    /// The path after the host for a link, or the text itself for a bare `owner/repo`; nil for any other host or scheme.
    private static func path(of text: String) -> String? {
        var rest = text
        if let range = text.range(of: "://") {
            guard ["http", "https"].contains(text[..<range.lowerBound].lowercased()) else { return nil }
            rest = String(text[range.upperBound...])
        } else if !hosts.contains(where: { text.lowercased().hasPrefix($0 + "/") }) {
            return text
        }
        let host = rest.prefix { $0 != "/" }
        guard hosts.contains(host.lowercased()) else { return nil }
        return String(rest.dropFirst(host.count + 1))
    }

    private static func isSafeSegment(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && !s.contains("/") && !s.contains("\\")
            && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
