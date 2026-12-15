import Testing
import Foundation
@testable import EditRunKit

@Suite struct ConfinedFilePrefixTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ConfinedPrefix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func readsOnlyTheFirstBytesOfALargeFile() throws {
        let dir = try scratch()
        try Data((0..<1_000).map { UInt8($0 % 256) }).write(to: dir.appendingPathComponent("exe"))
        #expect(ConfinedFile.readPrefix(under: dir, path: ["exe"], count: 16) == Data((0..<16).map { UInt8($0) }))
    }

    @Test func aFileShorterThanTheRequestedPrefixIsRefused() throws {
        let dir = try scratch()
        try Data("short".utf8).write(to: dir.appendingPathComponent("exe"))
        #expect(ConfinedFile.readPrefix(under: dir, path: ["exe"], count: 16) == nil)
    }

    @Test func aSymlinkIsRefused() throws {
        let dir = try scratch()
        try Data(repeating: 1, count: 64).write(to: dir.appendingPathComponent("real"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("exe"),
                                                   withDestinationURL: dir.appendingPathComponent("real"))
        #expect(ConfinedFile.readPrefix(under: dir, path: ["exe"], count: 16) == nil)
    }

    @Test func aFifoIsRefusedWithoutBlocking() throws {
        let dir = try scratch()
        #expect(mkfifo(dir.appendingPathComponent("exe").path, 0o644) == 0)
        #expect(ConfinedFile.readPrefix(under: dir, path: ["exe"], count: 16) == nil)
    }
}
