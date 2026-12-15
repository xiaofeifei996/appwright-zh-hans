import Testing
import Foundation
@testable import EditRunKit

/// Answers from `respond` and records each request's URL and headers.
final class ScriptedHeaderFetcher: AssetFetching, @unchecked Sendable {
    struct Request { let url: String; let headers: [String: String] }
    private let lock = NSLock()
    private var log: [Request] = []
    private let respond: @Sendable (URL) -> AssetHop

    init(_ respond: @escaping @Sendable (URL) -> AssetHop) { self.respond = respond }

    var requests: [Request] { lock.withLock { log } }

    func get(_ url: URL) async throws -> AssetHop { try await get(url, maxBytes: .max, headers: [:]) }
    func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop {
        lock.withLock { log.append(Request(url: url.absoluteString, headers: headers)) }
        return respond(url)
    }
}

@Suite struct GitHubRepoSourceTests {
    private static let sha = String(repeating: "ab", count: 20)
    private let resolver = FakeResolver(table: [
        "api.github.com": [IPAddress.parseLiteral("140.82.112.5")!],
        "codeload.github.com": [IPAddress.parseLiteral("140.82.112.10")!],
    ])
    private let work: URL

    init() throws { work = try makeScratchDirectory() }
    private func cleanUp() { try? FileManager.default.removeItem(at: work) }

    private static func text(_ s: String, status: Int = 200) -> AssetHop {
        .body(status: status, contentLength: s.utf8.count, chunks: chunkStream([Data(s.utf8)]), remoteAddress: { publicPeer })
    }

    private static var tarball: AssetHop {
        var tar = TarBuilder()
        tar.add("o-r-abab/", kind: .directory)
        tar.add("o-r-abab/Package.swift", "// swift-tools-version: 5.9")
        tar.add("o-r-abab/App/", kind: .directory)
        tar.add("o-r-abab/App/A.swift", "@main struct A {}")
        let bytes = Data(GzipBuilder.tarGz(tar.finished()))
        return .body(status: 200, contentLength: bytes.count, chunks: chunkStream([bytes]), remoteAddress: { publicPeer })
    }

    /// A GitHub where `o/r` exists, its default branch is `main`, and `branches` resolve to the fixture commit.
    private static func github(branches: Set<String> = ["main"], repoStatus: Int = 200) -> @Sendable (URL) -> AssetHop {
        { url in
            let path = url.path
            switch url.host {
            case "codeload.github.com": return tarball
            case "api.github.com" where path == "/repos/o/r":
                return repoStatus == 200 ? text(#"{"default_branch":"main","name":"r"}"#) : text("{}", status: repoStatus)
            case "api.github.com" where path.hasPrefix("/repos/o/r/commits/"):
                let ref = String(url.absoluteString.split(separator: "/commits/", maxSplits: 1)[1]).removingPercentEncoding ?? ""
                return branches.contains(ref) ? text(sha) : text("{}", status: 404)
            case "api.github.com" where path.hasPrefix("/repos/o/r/tarball/"): return tarball
            default: return text("{}", status: 404)
            }
        }
    }

    private func source(_ fetcher: ScriptedHeaderFetcher, token: String? = nil) -> GitHubRepoSource {
        GitHubRepoSource(fetch: GuardedFetch(fetcher: fetcher, resolver: resolver), token: token)
    }

    private func input(_ tree: [String] = []) -> GitHubImportInput { GitHubImportInput(owner: "o", repo: "r", treeSegments: tree) }

    @Test func noRefUsesTheDefaultBranch() async throws {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github())
        let result = try await source(fetcher).fetch(input(), into: work)
        #expect(result.origin == ProjectOrigin(repo: "o/r", ref: "main", sha: Self.sha, subdir: nil))
        #expect(listFiles(result.root) == ["App/A.swift", "Package.swift"])
        #expect(fetcher.requests.map(\.url).last == "https://codeload.github.com/o/r/tar.gz/\(Self.sha)")
        #expect(fetcher.requests.allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test func aSlashedBranchAndASubdirAreSplitByAskingGitHub() async throws {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github(branches: ["feature/x"]))
        let result = try await source(fetcher).fetch(input(["feature", "x", "App"]), into: work)
        #expect(result.origin == ProjectOrigin(repo: "o/r", ref: "feature/x", sha: Self.sha, subdir: "App"))
        #expect(listFiles(result.root) == ["A.swift"])
        let lookups = fetcher.requests.map(\.url).filter { $0.contains("/commits/") }
        #expect(lookups == ["https://api.github.com/repos/o/r/commits/feature", "https://api.github.com/repos/o/r/commits/feature/x"])
        #expect(fetcher.requests.first?.headers["Accept"] == GitHubAuth.shaAccept)
    }

    @Test func aMissingSubdirIsAnError() async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github())
        await #expect(throws: GitHubImportError.subdirNotFound("Nope")) { try await source(fetcher).fetch(input(["main", "Nope"]), into: work) }
    }

    @Test func anUnknownRefInAnExistingRepoSaysSo() async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github())
        await #expect(throws: GitHubImportError.refNotFound("nope/deeper")) {
            try await source(fetcher).fetch(input(["nope", "deeper"]), into: work)
        }
    }

    @Test func aMissingRepoWithoutATokenSuggestsAddingOne() async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github(repoStatus: 404))
        await #expect(throws: GitHubImportError.notFound(repo: "o/r", hasToken: false)) { try await source(fetcher).fetch(input(), into: work) }
        let error = GitHubImportError.notFound(repo: "o/r", hasToken: false)
        #expect(error.localizedDescription.contains("token"))
    }

    @Test func aMissingRepoWithATokenIsNotFound() async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github(repoStatus: 404))
        await #expect(throws: GitHubImportError.notFound(repo: "o/r", hasToken: true)) {
            try await source(fetcher, token: "t").fetch(input(), into: work)
        }
    }

    @Test(arguments: [(401, GitHubImportError.invalidToken), (403, .rateLimited), (429, .rateLimited)])
    func statusErrorsAreMapped(status: Int, expected: GitHubImportError) async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github(repoStatus: status))
        await #expect(throws: expected) { try await source(fetcher, token: "t").fetch(input(), into: work) }
    }

    @Test func aTokenFetchesTheTarballThroughTheAPI() async throws {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github())
        _ = try await source(fetcher, token: "secret").fetch(input(), into: work)
        let tarball = try #require(fetcher.requests.last)
        #expect(tarball.url == "https://api.github.com/repos/o/r/tarball/\(Self.sha)")
        #expect(fetcher.requests.allSatisfy { $0.headers["Authorization"] == "Bearer secret" })
    }

    @Test(arguments: [["main", "..", "escape"], ["main", "App/../../escape"], ["..", "x"], ["main", ""], ["main", "a\\b"]])
    func unsafeTreeSegmentsAreRefusedBeforeAnyRequest(_ tree: [String]) async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: work.appendingPathComponent("escape"), withIntermediateDirectories: true)
        let fetcher = ScriptedHeaderFetcher(Self.github())
        await #expect(throws: GitHubImportError.self) { try await source(fetcher).fetch(input(tree), into: work) }
        #expect(fetcher.requests.isEmpty)
    }

    @Test func anUnsafeOwnerIsRefusedBeforeAnyRequest() async {
        defer { cleanUp() }
        let fetcher = ScriptedHeaderFetcher(Self.github())
        await #expect(throws: GitHubImportError.invalidInput("../r")) {
            try await source(fetcher).fetch(GitHubImportInput(owner: "..", repo: "r"), into: work)
        }
        #expect(fetcher.requests.isEmpty)
    }
}
