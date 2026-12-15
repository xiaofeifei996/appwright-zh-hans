import Foundation

/// Where a project imported from GitHub came from: `owner/repo`, the ref the user asked for, the commit it resolved to
/// and the folder inside the repo that became the project (nil for the repo root).
public struct ProjectOrigin: Codable, Equatable, Sendable {
    public let repo: String
    public let ref: String
    public let sha: String
    public let subdir: String?

    public init(repo: String, ref: String, sha: String, subdir: String? = nil) {
        self.repo = repo
        self.ref = ref
        self.sha = sha
        self.subdir = subdir
    }
}
