import Foundation
import Testing
@testable import EditRunKit

private let githubResolver = FakeResolver(table: [
    "api.github.com": [IPAddress.parseLiteral("140.82.112.5")!],
    "codeload.github.com": [IPAddress.parseLiteral("140.82.112.10")!],
    "github.com": [IPAddress.parseLiteral("140.82.112.3")!],
])

private func tagsJSON(_ tags: [(String, String)]) -> Data {
    let items = tags.map { "{\"name\":\"\($0.0)\",\"commit\":{\"sha\":\"\($0.1)\",\"url\":\"u\"}}" }
    return Data("[\(items.joined(separator: ","))]".utf8)
}

private func statusHop(_ status: Int) -> AssetHop {
    .body(status: status, contentLength: 0, chunks: chunkStream([]), remoteAddress: { publicPeer })
}

/// Records every URL asked for, answers from `respond`.
private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    func add(_ url: URL) { lock.lock(); urls.append(url.absoluteString); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return urls }
}

private func source(timeout: Duration = .seconds(60), sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) },
                    requests: Requests = Requests(), _ respond: @escaping @Sendable (URL) throws -> AssetHop) -> GitHubPackageSource {
    GitHubPackageSource(fetch: GuardedFetch(fetcher: ScriptedFetcher { url in requests.add(url); return try respond(url) },
                                            resolver: githubResolver, timeout: timeout, sleep: sleep))
}

private let identity = PackageIdentity(owner: "apple", repo: "swift-algorithms")

@Suite struct PackageURLTests {
    @Test(arguments: [
        ("https://github.com/apple/swift-algorithms", "apple/swift-algorithms"),
        ("https://github.com/apple/swift-algorithms.git", "apple/swift-algorithms"),
        ("https://github.com/Apple/Swift-Algorithms/", "apple/swift-algorithms"),
        ("  https://GitHub.com/siteline/swiftui-introspect  ", "siteline/swiftui-introspect"),
        ("https://github.com/o/r.with.dots.git", "o/r.with.dots"),
    ])
    func normalizesGitHubURLs(input: String, expected: String) throws {
        #expect(try PackageURL.normalize(input).id == expected)
    }

    @Test func theCanonicalURLIsLowercaseWithoutDotGit() throws {
        #expect(try PackageURL.normalize("https://github.com/Apple/Swift-Algorithms.git").canonicalURL == "https://github.com/apple/swift-algorithms")
    }

    @Test(arguments: [
        "http://github.com/a/b", "https://gitlab.com/a/b", "https://github.com/a", "https://github.com/a/b/c",
        "https://github.com/a/b?tab=readme", "https://github.com/a/b#x", "https://user@github.com/a/b",
        "https://github.com:8443/a/b", "git@github.com:a/b.git", "github.com/a/b", "https://www.github.com/a/b",
        "https://github.com/a/..", "https://github.com/-/b", "https://github.com/a/b%2Fc", "", "https://github.com//b",
        "https://api.github.com/repos/a/b", "https://github.com/a/b.git.git/",
    ])
    func rejectsEverythingElse(input: String) {
        #expect(throws: PackageSourceError.self) { try PackageURL.normalize(input) }
    }

    @Test func theRejectionTellsTheAgentWhatToUse() {
        do { _ = try PackageURL.normalize("https://gitlab.com/a/b"); Issue.record("accepted") }
        catch let error as PackageSourceError { #expect(error.message.contains("https://github.com/<owner>/<repo>")) }
        catch { Issue.record("wrong error") }
    }
}

@Suite struct GitHubPackageSourceTests {
    @Test func listsOnlyPlainSemverTagsWithTheirCommits() async throws {
        let requests = Requests()
        let s = source(requests: requests) { _ in
            okHop([tagsJSON([("1.2.1", "aaa"), ("v1.2.0", "bbb"), ("1.3.0-beta", "ccc"), ("release-1", "ddd"), ("0.9.0", "eee")])])
        }
        let tags = try await s.tags(of: identity)
        #expect(tags.map(\.name) == ["1.2.1", "v1.2.0", "0.9.0"])
        #expect(tags.map(\.commit) == ["aaa", "bbb", "eee"])
        #expect(tags.map(\.version) == [SemanticVersion(1, 2, 1), SemanticVersion(1, 2, 0), SemanticVersion(0, 9, 0)])
        #expect(requests.all == ["https://api.github.com/repos/apple/swift-algorithms/tags?per_page=100&page=1"])
    }

    @Test func pagesWhileFullAndStopsAtThree() async throws {
        let page = tagsJSON((0..<100).map { ("1.0.\($0)", "sha\($0)") })
        let requests = Requests()
        let s = source(requests: requests) { _ in okHop([page]) }
        let tags = try await s.tags(of: identity)
        #expect(tags.count == 300 || tags.count == 100, "duplicates collapse per name")
        #expect(requests.all.count == 3)
        #expect(requests.all.last?.hasSuffix("page=3") == true)
    }

    @Test func aShortFirstPageIsTheLastPage() async throws {
        let requests = Requests()
        let s = source(requests: requests) { _ in okHop([tagsJSON([("1.0.0", "a")])]) }
        _ = try await s.tags(of: identity)
        #expect(requests.all.count == 1)
    }

    @Test func aRepositoryWithNoReleaseTagsSaysSo() async throws {
        let s = source { _ in okHop([tagsJSON([("nightly", "a")])]) }
        await #expect(throws: PackageSourceError.noReleases(identity)) { try await s.tags(of: identity) }
    }

    @Test func aMissingRepositoryIsNotFound() async {
        let s = source { _ in statusHop(404) }
        await #expect(throws: PackageSourceError.notFound(identity)) { try await s.tags(of: identity) }
    }

    @Test(arguments: [403, 429])
    func aRateLimitBecomesAClearError(status: Int) async {
        let s = source { _ in statusHop(status) }
        await #expect(throws: PackageSourceError.rateLimited) { try await s.tags(of: identity) }
        #expect(PackageSourceError.rateLimited.message.contains("rate limit"))
    }

    @Test func malformedTagJSONFailsCleanly() async {
        let s = source { _ in okHop([Data("{\"message\":\"nope\"}".utf8)]) }
        await #expect(throws: PackageSourceError.self) { try await s.tags(of: identity) }
    }

    @Test func aTagsResponseOverOneMegabyteIsRefused() async {
        let big = Data(repeating: 0x20, count: (1 << 20) + 10)
        let s = source { _ in okHop([big]) }
        await #expect(throws: PackageSourceError.self) { try await s.tags(of: identity) }
    }

    @Test func archivesComeFromCodeloadByTag() async throws {
        let requests = Requests()
        let bytes = Data(repeating: 7, count: 100)
        let s = source(requests: requests) { _ in okHop([bytes], length: bytes.count) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try await s.archive(of: identity, tag: PackageTag(name: "v1.2.0", version: SemanticVersion(1, 2, 0), commit: nil), to: file)
        #expect(requests.all == ["https://codeload.github.com/apple/swift-algorithms/tar.gz/refs/tags/v1.2.0"])
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func anArchiveOverTheCapIsRefusedByLengthAndByStreaming() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let tag = PackageTag(name: "1.0.0", version: SemanticVersion(1, 0, 0), commit: nil)
        let byLength = source { _ in okHop([Data(count: 10)], length: PackageLimits.standard.compressedBytes + 1) }
        await #expect(throws: PackageSourceError.tooLarge) { try await byLength.archive(of: identity, tag: tag, to: file) }
        let chunk = Data(count: 1 << 20)
        let streamed = source { _ in okHop(Array(repeating: chunk, count: 26)) }
        await #expect(throws: PackageSourceError.tooLarge) { try await streamed.archive(of: identity, tag: tag, to: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path), "a refused download leaves no file")
    }

    @Test func aRedirectToAPrivateAddressIsRefusedBeforeConnecting() async {
        let requests = Requests()
        let s = source(requests: requests) { url in
            url.host == "api.github.com" ? .redirect(status: 302, location: "https://127.0.0.1/steal") : okHop([Data()])
        }
        await #expect(throws: PackageSourceError.self) { try await s.tags(of: identity) }
        #expect(requests.all.count == 1, "the private hop was never fetched")
    }

    @Test func aMissingOrPrivatePeerFailsTheFetch() async {
        let s = source { _ in okHop([tagsJSON([("1.0.0", "a")])], remote: IPAddress.parseLiteral("10.0.0.7")) }
        await #expect(throws: PackageSourceError.self) { try await s.tags(of: identity) }
        let unverified = source { _ in okHop([tagsJSON([("1.0.0", "a")])], remote: nil) }
        await #expect(throws: PackageSourceError.self) { try await unverified.tags(of: identity) }
    }

    @Test func aStalledServerTimesOut() async {
        let s = source(timeout: .seconds(1), sleep: { _ in }) { _ in okHop([], hang: true) }
        await #expect(throws: PackageSourceError.timedOut) { try await s.tags(of: identity) }
    }
}
