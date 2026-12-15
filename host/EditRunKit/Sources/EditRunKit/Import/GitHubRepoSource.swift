import Foundation

public enum GitHubImportError: Error, Equatable, LocalizedError {
    case notFound(repo: String, hasToken: Bool)
    case invalidToken
    case rateLimited
    case refNotFound(String)
    case subdirNotFound(String)
    case tooLarge
    case timedOut
    case cancelled
    case badResponse
    case network(String)
    case archive(String)
    /// An owner, repo or path segment that isn't safe to put in a URL or a file path.
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let repo, false): "Couldn't find \(repo). It doesn't exist, or it's private — add a GitHub token in Settings."
        case .notFound(let repo, true): "Couldn't find \(repo), or the token can't see it."
        case .invalidToken: "GitHub refused the token. Replace it in Settings."
        case .rateLimited: "GitHub's rate limit was hit. Wait a while, or add a GitHub token in Settings."
        case .refNotFound(let ref): "No branch, tag or commit named “\(ref)” in this repo."
        case .subdirNotFound(let dir): "The folder “\(dir)” isn't in the repo."
        case .tooLarge: "The repo is too large to import (25 MB compressed at most)."
        case .timedOut: "GitHub took too long to answer."
        case .cancelled: "Cancelled."
        case .badResponse: "GitHub's answer wasn't what was expected."
        case .network(let detail): "Couldn't reach GitHub: \(detail)"
        case .archive(let detail): "The repo's archive couldn't be unpacked: \(detail)"
        case .invalidInput(let text): "“\(text)” isn't a valid GitHub repo path."
        }
    }
}

/// What a GitHub import fetched: the folder that becomes the project, and where it came from.
public struct GitHubRepoFetch: Equatable, Sendable {
    public let root: URL
    public let origin: ProjectOrigin
    public init(root: URL, origin: ProjectOrigin) { self.root = root; self.origin = origin }
}

/// Resolves a GitHub input to a commit and unpacks that commit's tarball. Without a token it uses the anonymous API and
/// codeload, as packages do; with one, the API's tarball endpoint (which redirects to a signed codeload URL), and the
/// token goes only to `api.github.com` (`GitHubAuth`).
public struct GitHubRepoSource: Sendable {
    /// Leading tree segments tried as a ref; each try is one API call.
    public static let maxRefSegments = 10
    public static let metadataBytes = 1 << 20

    private let fetch: GuardedFetch
    private let token: String?
    private let limits: PackageLimits

    public init(fetch: GuardedFetch, token: String?, limits: PackageLimits = .standard) {
        self.fetch = fetch
        self.token = token.flatMap { $0.isEmpty ? nil : $0 }
        self.limits = limits
    }

    /// Downloads and unpacks into `workDirectory` (which the caller owns and removes).
    public func fetch(_ input: GitHubImportInput, into workDirectory: URL) async throws(GitHubImportError) -> GitHubRepoFetch {
        try Self.validate(input)
        let (ref, sha, subdir) = try await resolve(input)
        let archive = workDirectory.appendingPathComponent("repo.tar.gz")
        let unpacked = workDirectory.appendingPathComponent("repo")
        try await call(input) {
            try await fetch.download(tarballURL(input, sha: sha), maxBytes: limits.compressedBytes, to: archive,
                                     headers: GitHubAuth.headers(token: token))
        }
        do {
            _ = try PackageArchive.extract(archive: archive, to: unpacked, limits: limits)
        } catch let error as PackageArchiveError where error == .tooLarge {
            throw .tooLarge
        } catch let error as PackageArchiveError {
            throw .archive(error.message)
        } catch {
            throw .archive(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: archive)
        var root = unpacked
        if let subdir {
            root = subdir.split(separator: "/").reduce(unpacked) { $0.appendingPathComponent(String($1)) }
            let type = (try? FileManager.default.attributesOfItem(atPath: root.path))?[.type] as? FileAttributeType
            let base = unpacked.standardizedFileURL.path + "/"
            guard root.standardizedFileURL.path.hasPrefix(base), root.resolvingSymlinksInPath().path.hasPrefix(
                unpacked.resolvingSymlinksInPath().path + "/"), type == .typeDirectory else { throw .subdirNotFound(subdir) }
        }
        return GitHubRepoFetch(root: root, origin: ProjectOrigin(repo: input.repoID, ref: ref, sha: sha, subdir: subdir))
    }

    /// The input is re-checked here, whoever built it: its parts go into URLs and the subdir into a file path.
    private static func validate(_ input: GitHubImportInput) throws(GitHubImportError) {
        guard PackageURL.isOwner(input.owner), !input.owner.isEmpty, PackageURL.isRepo(input.repo), !input.repo.isEmpty else {
            throw .invalidInput(input.repoID)
        }
        for segment in input.treeSegments {
            let safe = !segment.isEmpty && segment != "." && segment != ".." && !segment.contains("/") && !segment.contains("\\")
                && !segment.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            guard safe else { throw .invalidInput(segment) }
        }
    }

    // MARK: Ref to commit

    /// The ref, its commit and the subdir. Without tree segments, the default branch. Otherwise the shortest run of
    /// leading segments GitHub knows as a ref wins, and the rest is the subdir.
    private func resolve(_ input: GitHubImportInput) async throws(GitHubImportError) -> (String, String, String?) {
        if input.treeSegments.isEmpty {
            let branch = try await defaultBranch(input)
            guard let sha = try await commit(input, ref: branch.split(separator: "/").map(String.init)) else {
                throw .refNotFound(branch)
            }
            return (branch, sha, nil)
        }
        let segments = input.treeSegments
        for count in 1...min(segments.count, Self.maxRefSegments) {
            guard let sha = try await commit(input, ref: Array(segments[..<count])) else { continue }
            let rest = segments[count...]
            return (segments[..<count].joined(separator: "/"), sha, rest.isEmpty ? nil : rest.joined(separator: "/"))
        }
        // Every lookup was a 404: tell a missing (or private) repo apart from a missing ref.
        _ = try await defaultBranch(input)
        throw .refNotFound(segments.joined(separator: "/"))
    }

    private func defaultBranch(_ input: GitHubImportInput) async throws(GitHubImportError) -> String {
        let url = apiURL(input, path: [])
        let data = try await call(input) {
            try await fetch.data(url, maxBytes: Self.metadataBytes, headers: GitHubAuth.headers(token: token))
        }
        struct Repo: Decodable { let default_branch: String }
        guard let branch = try? JSONDecoder().decode(Repo.self, from: data).default_branch, !branch.isEmpty else { throw .badResponse }
        return branch
    }

    /// The commit `ref` names, or nil when GitHub answers 404.
    private func commit(_ input: GitHubImportInput, ref: [String]) async throws(GitHubImportError) -> String? {
        let url = apiURL(input, path: ["commits"] + ref)
        let data: Data
        do {
            data = try await fetch.data(url, maxBytes: Self.metadataBytes,
                                        headers: GitHubAuth.headers(token: token, accept: GitHubAuth.shaAccept))
        } catch GuardedFetchError.status(404) {
            return nil
        } catch {
            throw map(error, input: input)
        }
        let sha = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit) else { throw .badResponse }
        return sha
    }

    // MARK: URLs and errors

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func encode(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: unreserved) ?? component
    }

    private func apiURL(_ input: GitHubImportInput, path: [String]) -> URL {
        let parts = ["repos", input.owner, input.repo] + path
        return URL(string: "https://api.github.com/" + parts.map(Self.encode).joined(separator: "/"))!
    }

    private func tarballURL(_ input: GitHubImportInput, sha: String) -> URL {
        if token != nil { return apiURL(input, path: ["tarball", sha]) }
        return URL(string: "https://codeload.github.com/\(Self.encode(input.owner))/\(Self.encode(input.repo))/tar.gz/\(sha)")!
    }

    private func call<T>(_ input: GitHubImportInput, _ body: () async throws -> T) async throws(GitHubImportError) -> T {
        do { return try await body() } catch { throw map(error, input: input) }
    }

    private func map(_ error: any Error, input: GitHubImportInput) -> GitHubImportError {
        guard let error = error as? GuardedFetchError else {
            return error is CancellationError ? .cancelled : .network(error.localizedDescription)
        }
        switch error {
        case .status(404): return .notFound(repo: input.repoID, hasToken: token != nil)
        case .status(401): return .invalidToken
        case .status(403), .status(429): return .rateLimited
        case .status(let code): return .network("GitHub answered HTTP \(code)")
        case .tooLarge: return .tooLarge
        case .timedOut: return .timedOut
        case .cancelled: return .cancelled
        case .blocked(let e): return .network(e.message)
        case .transport(let detail): return .network(detail)
        }
    }
}
