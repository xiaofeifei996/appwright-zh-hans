import Foundation

/// Reads release tags from GitHub's anonymous tags API and archives from codeload, through `GuardedFetch`.
public struct GitHubPackageSource: PackageSource {
    public static let maxTagPages = 3
    public static let tagsPageBytes = 1 << 20
    private static let perPage = 100

    private let fetch: GuardedFetch
    private let limits: PackageLimits

    public init(fetch: GuardedFetch, limits: PackageLimits = .standard) { self.fetch = fetch; self.limits = limits }

    public func tags(of identity: PackageIdentity) async throws -> [PackageTag] {
        var found: [PackageTag] = []
        var seen = Set<String>()
        for page in 1...Self.maxTagPages {
            let url = URL(string: "https://api.github.com/repos/\(identity.id)/tags?per_page=\(Self.perPage)&page=\(page)")!
            let data = try await get(url, identity: identity, maxBytes: Self.tagsPageBytes) { try await fetch.data(url, maxBytes: Self.tagsPageBytes) }
            guard let entries = try? JSONDecoder().decode([TagEntry].self, from: data) else { throw PackageSourceError.badResponse }
            for entry in entries where seen.insert(entry.name).inserted {
                guard let version = SemanticVersion(tag: entry.name) else { continue }
                found.append(PackageTag(name: entry.name, version: version, commit: entry.commit?.sha))
            }
            if entries.count < Self.perPage { break }
        }
        guard !found.isEmpty else { throw PackageSourceError.noReleases(identity) }
        return found
    }

    public func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        let encoded = tag.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag.name
        let url = URL(string: "https://codeload.github.com/\(identity.id)/tar.gz/refs/tags/\(encoded)")!
        try await get(url, identity: identity, maxBytes: limits.compressedBytes) {
            try await fetch.download(url, maxBytes: limits.compressedBytes, to: file)
        }
    }

    private func get<T>(_ url: URL, identity: PackageIdentity, maxBytes: Int, _ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as GuardedFetchError {
            switch error {
            case .status(403), .status(429): throw PackageSourceError.rateLimited
            case .status(404): throw PackageSourceError.notFound(identity)
            case .status(let code): throw PackageSourceError.network("GitHub answered HTTP \(code)")
            case .tooLarge: throw PackageSourceError.tooLarge
            case .timedOut: throw PackageSourceError.timedOut
            case .cancelled: throw PackageSourceError.cancelled
            case .blocked(let e): throw PackageSourceError.network(e.message)
            case .transport(let detail): throw PackageSourceError.network(detail)
            }
        }
    }

    private struct TagEntry: Decodable {
        struct Commit: Decodable { let sha: String }
        let name: String
        let commit: Commit?
    }
}
