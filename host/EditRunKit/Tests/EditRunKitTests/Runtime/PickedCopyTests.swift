import Foundation
import Testing
@testable import EditRunKit

@Suite struct PickedCopyTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "picked-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func discardsACopyInAnOwnedFolder() throws {
        let owned = try makeRoot()
        defer { try? FileManager.default.removeItem(at: owned) }
        let copy = owned.appending(path: "sdk.zip")
        try Data([1]).write(to: copy)

        #expect(PickedCopy.discard(copy, ownedFolders: [owned]))
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func leavesAFileOpenedInPlaceAlone() throws {
        let owned = try makeRoot()
        let elsewhere = try makeRoot()
        defer { try? FileManager.default.removeItem(at: owned); try? FileManager.default.removeItem(at: elsewhere) }
        let original = elsewhere.appending(path: "cert.p12")
        try Data([1]).write(to: original)

        #expect(!PickedCopy.discard(original, ownedFolders: [owned]))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func aFolderWithTheSamePrefixIsNotOwned() throws {
        let owned = try makeRoot()
        defer { try? FileManager.default.removeItem(at: owned) }
        let lookalike = URL(filePath: owned.path + "-other/file.zip")

        #expect(!PickedCopy.isOwned(lookalike, in: [owned]))
    }

    @Test func theOwnedFolderItselfIsNotDeleted() throws {
        let owned = try makeRoot()
        defer { try? FileManager.default.removeItem(at: owned) }

        #expect(!PickedCopy.discard(owned, ownedFolders: [owned]))
        #expect(FileManager.default.fileExists(atPath: owned.path))
    }
}
