import Testing
import Foundation
@testable import EditRunKit

private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 2_000_000)
}

private let document = PageDocument(title: "T", finalURL: "https://example.com/final", sections: [.init(heading: nil, level: 0, markdown: "x")], links: [])

@Suite struct WebPageCacheTests {
    private func make(_ clock: TestClock) -> (FileWebPageCache, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("web-cache-\(UUID().uuidString)")
        return (FileWebPageCache(directory: dir, clock: { clock.now }), dir)
    }

    @Test func aStoredPageIsAHitAndAMissBeforeThat() {
        let (cache, dir) = make(TestClock()); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(cache.get("https://example.com/final") == nil)
        cache.put(requested: "https://example.com/final", document: document)
        #expect(cache.get("https://example.com/final") == document)
    }

    @Test func theFragmentDoesNotChangeTheKey() {
        let (cache, dir) = make(TestClock()); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(requested: "https://example.com/final#intro", document: document)
        #expect(cache.get("https://example.com/final#other") == document)
    }

    @Test func entriesExpireAfterTwentyFourHours() {
        let clock = TestClock()
        let (cache, dir) = make(clock); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(requested: document.finalURL, document: document)
        clock.now += 24 * 3600
        #expect(cache.get(document.finalURL) == document)
        clock.now += 1
        #expect(cache.get(document.finalURL) == nil)
    }

    @Test func aRequestedURLThatRedirectedHitsTheCacheWithoutAFetch() {
        let (cache, dir) = make(TestClock()); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(requested: "https://short.example/x", document: document)
        #expect(cache.get("https://short.example/x") == document)
        #expect(cache.get("https://example.com/final") == document)
    }

    @Test func anAliasOutlivesNothingItPointsAt() {
        let clock = TestClock()
        let (cache, dir) = make(clock); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(requested: "https://short.example/x", document: document)
        // Replace the target with a newer fetch, then let only the alias age out.
        clock.now += 23 * 3600
        cache.put(requested: document.finalURL, document: document)
        clock.now += 2 * 3600
        #expect(cache.get("https://short.example/x") == nil)
        #expect(cache.get(document.finalURL) == document)
    }

    @Test func aCorruptEntryIsAMiss() throws {
        let (cache, dir) = make(TestClock()); defer { try? FileManager.default.removeItem(at: dir) }
        cache.put(requested: document.finalURL, document: document)
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) { try Data("nope".utf8).write(to: file) }
        #expect(cache.get(document.finalURL) == nil)
    }
}
