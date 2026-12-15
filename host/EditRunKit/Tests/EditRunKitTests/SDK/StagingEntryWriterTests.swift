import Foundation
import Testing
@testable import EditRunKit

@Suite struct StagingEntryWriterTests {
    private let dir: TempDir
    private var root: URL { dir.url.appendingPathComponent("staging") }
    private final class Journal: @unchecked Sendable {
        private let lock = NSLock(); private var paths: [String] = []
        func record(_ e: SDKIndex.Entry) { lock.lock(); paths.append(e.path); lock.unlock() }
        var recorded: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }
    private let journal = Journal()

    init() throws { dir = try TempDir("writer") }

    private func writer() throws -> StagingEntryWriter {
        try StagingEntryWriter(root: root, onCommitted: { [journal] in journal.record($0) })
    }

    private func file(_ path: String, _ data: Data, sha: String? = nil, transform: SDKIndex.Transform? = nil) -> SDKIndex.Entry {
        SDKIndex.Entry(path: path, kind: .file, mode: 0o644, chunk: 0, hdr: 0, size: data.count,
                       sha256: sha ?? sha256Hex(data), transform: transform)
    }

    private func write(_ entry: SDKIndex.Entry, _ data: Data, with w: StagingEntryWriter, split: Int = 3) throws {
        let out = try w.open(entry)
        for part in pieces(data, sizes: [split]) { try part.withUnsafeBytes { try out.write($0) } }
        try out.close()
    }

    private func leftovers() -> [String] {
        (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).sorted()
    }

    @Test func writesTheFileAndRecordsItAfterTheRename() throws {
        let data = Data("hello sdk".utf8)
        try write(file("usr/include/a.h", data), data, with: writer())
        #expect(try Data(contentsOf: root.appendingPathComponent("usr/include/a.h")) == data)
        #expect(journal.recorded == ["usr/include/a.h"])
        #expect(!leftovers().contains { $0.hasSuffix(".part") })
    }

    @Test func checksumMismatchLeavesNoFile() throws {
        let data = Data("tampered".utf8)
        let entry = file("usr/include/b.h", data, sha: sha256Hex(Data("original".utf8)))
        #expect(throws: StagingError.checksumMismatch("usr/include/b.h")) { try write(entry, data, with: writer()) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("usr/include/b.h").path))
        #expect(!leftovers().contains { $0.hasSuffix(".part") })
        #expect(journal.recorded.isEmpty)
    }

    @Test func appliesTbdTransformBeforeHash() throws {
        let raw = Data("targets: [ arm64e-ios, arm64e.x1-ios ]\n".utf8)
        let fixed = Data("targets: [ arm64-ios, arm64e-ios ]\n".utf8)
        let entry = SDKIndex.Entry(path: "usr/lib/libz.tbd", kind: .file, mode: 0o644, chunk: 0, hdr: 0, size: raw.count,
                                   sha256: sha256Hex(fixed), transform: .tbdArm64)
        try write(entry, raw, with: writer())
        #expect(try Data(contentsOf: root.appendingPathComponent("usr/lib/libz.tbd")) == fixed)
    }

    @Test func discardRemovesThePartFile() throws {
        let out = try writer().open(file("a/b.h", Data("xyz".utf8)))
        try Data("x".utf8).withUnsafeBytes { try out.write($0) }
        out.discard()
        #expect(leftovers().allSatisfy { !$0.hasSuffix(".part") })
        #expect(journal.recorded.isEmpty)
    }

    @Test func refusesPathOutsideRoot() throws {
        let entry = file("../escaped.h", Data("x".utf8))  // bypasses SDKIndex.validate
        #expect(throws: StagingError.pathOutsideRoot("../escaped.h")) { try writer().open(entry) }
        #expect(!FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("escaped.h").path))
    }

    @Test func refusesPathThroughASymlinkLeavingTheRoot() throws {
        let w = try writer()
        let outside = dir.url.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("esc"), withDestinationURL: outside)
        #expect(throws: StagingError.pathOutsideRoot("esc/x.h")) { try w.open(file("esc/x.h", Data("x".utf8))) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func createsDirsAndSymlinksFromTheIndex() throws {
        let entries = [SDKIndex.Entry(path: "usr/lib/swift", kind: .dir, mode: 0o755),
                       SDKIndex.Entry(path: "usr/lib/current", kind: .symlink, target: "swift")]
        let w = try writer()
        try w.createDirectoriesAndSymlinks(entries)
        try w.createDirectoriesAndSymlinks(entries)  // idempotent, for resume
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("usr/lib/swift").path, isDirectory: &isDir) && isDir.boolValue)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("usr/lib/current").path) == "swift")
    }
}
