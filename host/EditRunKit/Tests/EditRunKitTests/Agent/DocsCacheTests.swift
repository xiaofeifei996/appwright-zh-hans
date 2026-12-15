import Testing
import Foundation
@testable import EditRunKit

private final class FakeClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

private func makeCache(_ clock: FakeClock) throws -> (FileDocsCache, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("docs-cache-\(UUID().uuidString)")
    return (FileDocsCache(directory: dir, clock: { clock.now }), dir)
}

private let page = DocsPage(title: "Button", label: "SwiftUI › Button", text: "# Button")
private let path = "documentation/swiftui/button"

struct DocsCacheTests {
    @Test func hitReturnsStoredPage() throws {
        let (cache, dir) = try makeCache(FakeClock()); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(cache.get(path) == nil)
        cache.put(path, page)
        #expect(cache.get(path) == page)
    }

    @Test func expiresAfterTTLAndDeletesFile() throws {
        let clock = FakeClock()
        let (cache, dir) = try makeCache(clock); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(path, page)
        clock.now += FileDocsCache.defaultTTL
        #expect(cache.get(path) == page)
        clock.now += 1
        #expect(cache.get(path) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func corruptFileIsAMissAndRemoved() throws {
        let (cache, dir) = try makeCache(FakeClock()); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(path, page)
        let file = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        try Data("not json".utf8).write(to: file)
        #expect(cache.get(path) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func storedPathMismatchIsAMiss() throws {
        let (cache, dir) = try makeCache(FakeClock()); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(path, page)
        let file = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let other = "documentation/swiftui/list"
        try FileManager.default.moveItem(at: file, to: dir.appendingPathComponent(FileDocsCache.fileName(for: other)))
        #expect(cache.get(other) == nil)
    }

    @Test func fileNameIsHexDigestNotThePath() {
        let name = FileDocsCache.fileName(for: "documentation/../../etc/passwd")
        #expect(name.range(of: "^[0-9a-f]{64}\\.json$", options: .regularExpression) != nil)
    }

    @Test func initSweepsExpiredAndCorruptEntriesButKeepsFreshOnes() throws {
        let clock = FakeClock()
        let (cache, dir) = try makeCache(clock); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put("documentation/swiftui/old", page)
        clock.now += FileDocsCache.defaultTTL + 1
        cache.put("documentation/swiftui/fresh", page)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("junk.json"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 3)

        let reopened = FileDocsCache(directory: dir, clock: { clock.now })
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)
        #expect(reopened.get("documentation/swiftui/fresh") == page)
    }
}
