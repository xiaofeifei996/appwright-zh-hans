import CryptoKit
import Foundation
import Testing
@testable import EditRunKit

@Suite struct SDKIndexTests {
    /// The fixture index as a mutable JSON tree, re-encoded after `edit`.
    private func editedIndex(_ edit: (inout [String: Any]) -> Void) throws -> Data {
        var doc = try #require(try JSONSerialization.jsonObject(with: SDKFixture.indexBytes()) as? [String: Any])
        edit(&doc)
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
    }

    private func editEntry(_ path: String, _ edit: @escaping (inout [String: Any]) -> Void) throws -> Data {
        try editedIndex { doc in
            var entries = doc["entries"] as! [[String: Any]]
            let i = entries.firstIndex { $0["path"] as? String == path }!
            edit(&entries[i])
            doc["entries"] = entries
        }
    }

    private struct Source: SDKIndexSource {
        let data: Data?
        func bytes() async throws -> Data {
            guard let data else { throw URLError(.notConnectedToInternet) }
            return data
        }
    }

    private func pin(_ sha: String) -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: sha, resourceName: "sample-index")
    }

    @Test func decodesTheFixture() throws {
        let index = try SDKIndex.decode(SDKFixture.indexBytes())
        #expect(index.sdkVersion == "99.0")
        #expect(index.files.count == index.totals.files)
        #expect(index.entries.contains { $0.kind == .symlink && $0.target == "swift" })
        #expect(index.entries.first { $0.path.hasSuffix("Big.tbd") }?.transform == .tbdArm64)
    }

    /// The Testing component index (`make_fixture.py --component testing`) is an ordinary format-1 index
    /// rooted at the platform's Developer dir; the existing validator accepts it and its pin check applies.
    @Test func loadsTheTestingComponentIndexThroughTheSameLoader() async throws {
        let pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: try SDKFixture.testingIndexSHA256(),
                                 resourceName: "sample-testing-index")
        let loader = SDKIndexLoader(bundled: Source(data: try SDKFixture.testingIndexBytes()), remote: nil, pin: pin)
        let index = try await loader.load()
        #expect(index.sdkPrefix.hasSuffix("/iPhoneOS.platform/Developer"))
        #expect(index.files.count == index.totals.files)
        #expect(index.files.contains { $0.path.hasSuffix("Testing.framework/Testing") })
        #expect(index.files.contains { $0.src != nil })
    }

    @Test func rejectsHashMismatch() async throws {
        let loader = SDKIndexLoader(bundled: Source(data: try SDKFixture.indexBytes()), remote: nil,
                                    pin: pin(String(repeating: "0", count: 64)))
        await #expect(throws: SDKIndexError.hashMismatch) { try await loader.load() }
    }

    @Test func loadsTheBundledCopyWhenItMatchesThePin() async throws {
        let loader = SDKIndexLoader(bundled: Source(data: try SDKFixture.indexBytes()), remote: nil,
                                    pin: pin(try SDKFixture.indexSHA256()))
        #expect(try await loader.load().sdkVersion == "99.0")
    }

    @Test func fallsBackToTheRemoteCopyWhenTheBundledOneFails() async throws {
        let loader = SDKIndexLoader(bundled: Source(data: Data("tampered".utf8)),
                                    remote: Source(data: try SDKFixture.indexBytes()),
                                    pin: pin(try SDKFixture.indexSHA256()))
        #expect(try await loader.load().sdkVersion == "99.0")
    }

    @Test func rejectsParentTraversalPath() throws {
        let data = try editEntry("SDKSettings.json") { $0["path"] = "usr/../../etc/passwd" }
        #expect(throws: SDKIndexError.invalidPath("usr/../../etc/passwd")) { try SDKIndex.decode(data) }
    }

    @Test(arguments: ["/etc/passwd", "", "a//b", "./a", "a/"])
    func rejectsMalformedPaths(path: String) throws {
        let data = try editEntry("SDKSettings.json") { $0["path"] = path }
        #expect(throws: SDKIndexError.invalidPath(path)) { try SDKIndex.decode(data) }
    }

    @Test func rejectsNonNFCPath() throws {
        let decomposed = "caf\u{0065}\u{0301}.h"
        let data = try editEntry("SDKSettings.json") { $0["path"] = decomposed }
        #expect(throws: SDKIndexError.self) { try SDKIndex.decode(data) }
    }

    @Test func rejectsSymlinkEscapingRoot() throws {
        let data = try editEntry("usr/lib/current") { $0["target"] = "../../../.." }
        #expect(throws: SDKIndexError.symlinkEscapes("usr/lib/current")) { try SDKIndex.decode(data) }
    }

    @Test func rejectsAbsoluteSymlinkTarget() throws {
        let data = try editEntry("usr/lib/current") { $0["target"] = "/usr/lib" }
        #expect(throws: SDKIndexError.symlinkEscapes("usr/lib/current")) { try SDKIndex.decode(data) }
    }

    @Test func rejectsDuplicatePaths() throws {
        let data = try editEntry("usr/lib/data.bin") { $0["path"] = "SDKSettings.json" }
        #expect(throws: SDKIndexError.duplicatePath("SDKSettings.json")) { try SDKIndex.decode(data) }
    }

    @Test func rejectsUnknownFormat() throws {
        let data = try editedIndex { $0["format"] = 2; $0["entries"] = "whatever v2 looks like" }
        #expect(throws: SDKIndexError.unsupportedFormat(2)) { try SDKIndex.decode(data) }
    }

    @Test func rejectsAFileWhoseChunksAreNotAllListed() throws {
        let big = "System/Library/Frameworks/Big.framework/Headers/Big.h"
        let index = try SDKIndex.decode(SDKFixture.indexBytes())
        let entry = try #require(index.entries.first { $0.path == big })
        let dropped = try #require(entry.chunk) + 1
        let data = try editedIndex { doc in
            doc["chunks"] = (doc["chunks"] as! [[String: Any]]).filter { $0["i"] as? Int != dropped }
        }
        #expect(throws: SDKIndexError.self) { try SDKIndex.decode(data) }
    }

    @Test func groupsAdjacentChunksIntoRuns() throws {
        let index = try SDKIndex.decode(SDKFixture.indexBytes())
        let ids = index.chunks.map(\.i)
        let runs = index.runs
        #expect(runs.flatMap { $0.chunks.map(\.i) } == ids)
        for run in runs {
            #expect(zip(run.chunks, run.chunks.dropFirst()).allSatisfy { $0.i + 1 == $1.i })
            #expect(run.byteRange == run.chunks.first!.off..<(run.chunks.last!.off + run.chunks.last!.clen))
        }
        for (a, b) in zip(runs, runs.dropFirst()) { #expect(a.chunks.last!.i + 1 < b.chunks.first!.i) }
        #expect(runs.flatMap(\.files).map(\.path).sorted() == index.files.map(\.path).sorted())
    }

    /// Whatever version is pinned: its committed index hashes to the pin and validates. Version-specific
    /// counts live in scripts/sdk-index/test_regression_272.py, so a version bump edits no Swift test.
    @Test func theCommittedIndexMatchesItsPinAndValidates() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../..").standardized
        for pin in SDKCatalog.iphoneos {
            let url = repo.appendingPathComponent("scripts/sdk-index/\(pin.resourceName).json")
            let index = try await SDKIndexLoader(bundled: FileIndexSource(url: url), remote: nil, pin: pin).load()
            #expect(index.sdkVersion == pin.sdkVersion)
            #expect(index.files.count == index.totals.files)
            #expect(!index.files.isEmpty && !index.runs.isEmpty)
        }
    }
}
