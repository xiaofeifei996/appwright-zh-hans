#if DEBUG
import EditRunKit
import Foundation

/// Serves GitHub's tags API and codeload archives for the fixture packages from the app bundle (`Packages/<Repo>-<tag>.tar.gz`,
/// made by `scripts/make-package-fixtures.sh`), so `-agent-e2e` adds a package without the network. Anything else is a 404.
struct StubPackageFetcher: AssetFetching {
    static let owner = "appwright-fixtures"

    private let directory: URL?
    init(directory: URL? = Bundle.main.url(forResource: "Packages", withExtension: nil)) { self.directory = directory }

    func get(_ url: URL) async throws -> AssetHop {
        let parts = url.path.split(separator: "/").map(String.init)
        if url.host == "api.github.com", parts.count == 4, parts[0] == "repos", parts[1] == Self.owner, parts[3] == "tags" {
            return respond(tagsJSON(repo: parts[2]))
        }
        if url.host == "codeload.github.com", parts.count == 6, parts[0] == Self.owner, parts[2] == "tar.gz", parts[3] == "refs", parts[4] == "tags" {
            return respond(archive(repo: parts[1], tag: parts[5]))
        }
        return respond(nil)
    }

    /// `[{"name": tag, "commit": {"sha": ...}}]` for every archive of `repo` (matched case-insensitively), or nil with none.
    private func tagsJSON(repo: String) -> Data? {
        let tags = archives().filter { $0.repo.lowercased() == repo.lowercased() }.map(\.tag)
        guard !tags.isEmpty else { return nil }
        let entries = tags.map { #"{"name":"\#($0)","commit":{"sha":"\#(Self.sha(for: $0))"}}"# }
        return Data("[\(entries.joined(separator: ","))]".utf8)
    }

    private func archive(repo: String, tag: String) -> Data? {
        guard let match = archives().first(where: { $0.repo.lowercased() == repo.lowercased() && $0.tag == tag }) else { return nil }
        return try? Data(contentsOf: match.file)
    }

    private func archives() -> [(repo: String, tag: String, file: URL)] {
        guard let directory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name in
            guard name.hasSuffix(".tar.gz") else { return nil }
            let stem = String(name.dropLast(".tar.gz".count))
            guard let dash = stem.lastIndex(of: "-") else { return nil }
            return (String(stem[..<dash]), String(stem[stem.index(after: dash)...]), directory.appendingPathComponent(name))
        }
    }

    /// A stable 40-hex commit for a tag, so the pin records one.
    private static func sha(for tag: String) -> String {
        String((tag.utf8.map { String(format: "%02x", $0) }.joined() + String(repeating: "0", count: 40)).prefix(40))
    }

    private func respond(_ body: Data?) -> AssetHop {
        let data = body ?? Data()
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            if !data.isEmpty { continuation.yield(data) }
            continuation.finish()
        }
        return .body(status: body == nil ? 404 : 200, contentLength: data.count, chunks: chunks, remoteAddress: { StubResolver.address })
    }
}
#endif
