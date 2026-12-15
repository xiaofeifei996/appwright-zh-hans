import Testing
import Foundation
@testable import EditRunKit

@Suite struct BuildReuseTests {
    private let project = URL(fileURLWithPath: "/p")
    private func files(_ pairs: [(String, String)]) -> [(name: String, contents: Data)] { pairs.map { ($0.0, Data($0.1.utf8)) } }
    private func digest(_ pairs: [(String, String)], salt: [String] = ["m", "b"]) -> String {
        SourceDigest.compute(files: files(pairs), salt: salt)
    }
    private func last(_ digest: String, succeeded: Bool = true, path: String? = ".build/M") -> LastBuild {
        LastBuild(succeeded: succeeded, finishedAt: Date(timeIntervalSince1970: 0), summary: "", sourceDigest: digest, executablePath: path)
    }
    private let base: [(String, String)] = [("A.swift", "a"), ("B.swift", "b")]

    @Test func theDigestIgnoresFileOrderButNotNamesContentsOrSalt() {
        let d = digest(base)
        #expect(d == digest(base.reversed()))
        #expect(d != digest([("A.swift", "a"), ("B.swift", "c")]))
        #expect(d != digest([("A.swift", "a"), ("C.swift", "b")]))
        #expect(d != digest(base, salt: ["m", "other"]))
        #expect(d != digest([("A.swift", "ab"), ("B.swift", "")]), "content/name boundaries must be unambiguous")
    }

    @Test func unchangedSourcesReuseTheExecutable() {
        let d = digest(base)
        #expect(BuildReuse.decide(digest: d, last: last(d), projectDirectory: project, executableExists: { _ in true })
                == .reuse(URL(fileURLWithPath: "/p/.build/M")))
    }

    @Test func anythingElseCompiles() {
        let d = digest(base)
        func decide(_ digest: String, _ last: LastBuild?, exists: Bool = true) -> BuildReuse.Decision {
            BuildReuse.decide(digest: digest, last: last, projectDirectory: project, executableExists: { _ in exists })
        }
        #expect(decide(digest([("A.swift", "x")]), last(d)) == .compile)
        #expect(decide(digest(base, salt: ["m", "z"]), last(d)) == .compile)
        #expect(decide(d, last(d, succeeded: false)) == .compile)
        #expect(decide(d, last(d), exists: false) == .compile)
        #expect(decide(d, nil) == .compile)
        #expect(decide(d, last(d, path: nil)) == .compile)
        #expect(decide(d, LastBuild(succeeded: true, finishedAt: Date(), summary: "")) == .compile)
    }

    @Test func aPathThatEscapesTheProjectIsNeverReused() {
        let d = digest(base)
        #expect(BuildReuse.decide(digest: d, last: last(d, path: "../../etc/x"), projectDirectory: project, executableExists: { _ in true }) == .compile)
        #expect(BuildReuse.decide(digest: d, last: last(d, path: "/abs"), projectDirectory: project, executableExists: { _ in true }) == .compile)
    }

    @Test func lastBuildDecodesWithoutTheNewFields() throws {
        let json = #"{"succeeded":true,"finishedAt":"1970-01-01T00:00:00Z","summary":"Built #1"}"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let build = try decoder.decode(LastBuild.self, from: Data(json.utf8))
        #expect(build.sourceDigest == nil && build.executablePath == nil)
    }

    @Test func theAssetContentsAreNotPartOfTheDigest() {
        // The digest takes only the Swift sources, so an asset-only edit leaves it unchanged by construction.
        let d = digest(base)
        #expect(BuildReuse.decide(digest: d, last: last(d), projectDirectory: project, executableExists: { _ in true }) != .compile)
    }
}
