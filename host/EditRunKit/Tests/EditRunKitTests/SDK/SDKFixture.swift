import Foundation
import Testing
@testable import EditRunKit

/// The synthetic SDK fixture written by `scripts/sdk-index/make_fixture.py`.
enum SDKFixture {
    static func data(_ name: String, _ ext: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/SDKIndex"))
        return try Data(contentsOf: url)
    }

    static func xip() throws -> Data { try data("sample", "xip") }
    static func cpio() throws -> Data { try data("sample", "cpio") }
    static func indexBytes() throws -> Data { try data("sample-index", "json") }
    static func indexSHA256() throws -> String {
        String(decoding: try data("sample-index", "sha256"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func testingIndexBytes() throws -> Data { try data("sample-testing-index", "json") }
    static func testingIndexSHA256() throws -> String {
        String(decoding: try data("sample-testing-index", "sha256"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Chunk records straight from the fixture JSON, so decoder tests don't depend on the index model.
    struct RawChunk: Decodable { let i: Int; let off: Int; let clen: Int; let ulen: Int; let uoff: Int; let raw: Bool }
    static func rawChunks() throws -> [RawChunk] {
        struct Doc: Decodable { let chunks: [RawChunk] }
        return try JSONDecoder().decode(Doc.self, from: indexBytes()).chunks
    }

    static func compressed(_ c: RawChunk, in xip: Data) -> Data { xip.subdata(in: c.off..<(c.off + c.clen)) }
    static func expected(_ c: RawChunk, in cpio: Data) -> Data { cpio.subdata(in: c.uoff..<(c.uoff + c.ulen)) }
}

/// Feeds `data` in the given piece sizes, then the rest in one piece.
func pieces(_ data: Data, sizes: [Int]) -> [Data] {
    var out: [Data] = [], pos = 0
    for size in sizes where pos < data.count {
        let end = min(pos + size, data.count)
        out.append(data.subdata(in: pos..<end)); pos = end
    }
    if pos < data.count { out.append(data.subdata(in: pos..<data.count)) }
    return out
}

/// A fresh directory under the temp dir, removed when the value goes away.
final class TempDir {
    let url: URL
    init(_ label: String = "sdk") throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

func sha256Hex(_ data: Data) -> String { MachOHash.sha256Hex(of: data) }
