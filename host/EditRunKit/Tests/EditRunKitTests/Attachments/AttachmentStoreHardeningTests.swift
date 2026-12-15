import Testing
import Foundation
@testable import EditRunKit

/// Symlinks, lying sizes, and names that must never come back once used.
@Suite struct AttachmentStoreHardeningTests {
    private let root: URL
    private let attachmentsDir: URL
    private let store: ProjectAttachmentStore
    private let staging: URL
    private static let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("harden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        attachmentsDir = root.appendingPathComponent("Attachments")
        store = ProjectAttachmentStore(directory: attachmentsDir, quota: 1024)
        staging = root.appendingPathComponent("staging")
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent("src-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        return url
    }

    private func stage(_ name: String, _ data: Data) throws -> StagedAttachment {
        try store.stage(from: file(name, data), originalName: name, into: staging).get()
    }

    // MARK: Symlinks and non-regular files

    @Test func aSymlinkSourceIsRejectedNotFollowed() throws {
        let outside = try file("secret.txt", Data(count: 5_000))
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let result = store.stage(from: link, originalName: "link.txt", into: staging)
        #expect(result == .failure(.unreadable))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty ?? true)
    }

    @Test func aDirectorySourceIsRejected() throws {
        let dir = root.appendingPathComponent("folder.txt")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(store.stage(from: dir, originalName: "folder.txt", into: staging) == .failure(.unreadable))
    }

    @Test func theStagedCopyIsARegularFileHoldingTheContents() throws {
        let staged = try stage("data.json", Data("{}".utf8))
        let type = try FileManager.default.attributesOfItem(atPath: staged.url.path)[.type] as? FileAttributeType
        #expect(type == .typeRegular)
    }

    @Test func aStagedFileSwappedForASymlinkIsRefusedAtCommit() throws {
        let staged = try stage("note.txt", Data("hi".utf8))
        let outside = try file("outside.txt", Data("private".utf8))
        try FileManager.default.removeItem(at: staged.url)
        try FileManager.default.createSymbolicLink(at: staged.url, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try store.commit([staged]) }
        #expect(store.list().isEmpty)
    }

    @Test func aSymlinkPlantedInTheFolderIsNeitherListedNorReadable() throws {
        let outside = try file("outside.txt", Data("private".utf8))
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: attachmentsDir.appendingPathComponent("evil.txt"),
                                                   withDestinationURL: outside)
        #expect(store.list().isEmpty)
        #expect(store.find("evil.txt") == nil)
        #expect(store.url(for: "evil.txt") == nil)
        #expect(throws: (any Error).self) { try store.read(name: "evil.txt", limit: 100) }
    }

    // MARK: Real sizes

    @Test func commitChecksTheQuotaAgainstTheRealStagedSize() throws {
        let staged = try stage("a.csv", Data(count: 100))
        try Data(count: 2_000).write(to: staged.url)  // grew after staging; `bytes` still says 100
        #expect(throws: AttachmentReject.projectFull) { try store.commit([staged]) }
        #expect(store.list().isEmpty)
    }

    @Test func aCommittedRefCarriesTheRealSize() throws {
        let staged = try stage("a.csv", Data(count: 100))
        try Data(count: 300).write(to: staged.url)
        #expect(try store.commit([staged]).map(\.bytes) == [300])
    }

    @Test func aStagedFileOverThePerFileLimitIsRefusedAtCommit() throws {
        let big = ProjectAttachmentStore(directory: attachmentsDir, quota: Int.max)
        let staged = try stage("a.csv", Data(count: 10))
        try Data(count: AttachmentLimits.fileBytes + 1).write(to: staged.url)
        #expect(throws: (any Error).self) { try big.commit([staged]) }
    }

    // MARK: Reserved names

    @Test func aDeletedNameIsNeverHandedOutAgain() throws {
        let first = try store.commit([stage("data.json", Data("one".utf8))])
        #expect(first.map(\.name) == ["data.json"])
        try store.delete(name: "data.json")
        let second = try store.commit([stage("data.json", Data("two".utf8))])
        #expect(second.map(\.name) == ["data-2.json"])
        #expect(store.find("data.json") == nil, "the old reference no longer resolves")
        #expect(store.url(for: "data.json") == nil)
        #expect(try store.read(name: "data-2.json", limit: 10) == Data("two".utf8))
    }

    @Test func theReservationSurvivesANewStoreInstance() throws {
        _ = try store.commit([stage("data.json", Data("one".utf8))])
        try store.delete(name: "data.json")
        let reopened = ProjectAttachmentStore(directory: attachmentsDir, quota: 1024)
        #expect(try reopened.commit([stage("data.json", Data("two".utf8))]).map(\.name) == ["data-2.json"])
    }

    @Test func theReservationFileIsHiddenAndNeverCounted() throws {
        let tight = ProjectAttachmentStore(directory: attachmentsDir, quota: 10)
        _ = try tight.commit([stage("a.csv", Data(count: 5))])
        try tight.delete(name: "a.csv")
        #expect(tight.list().isEmpty)
        #expect(tight.totalBytes() == 0)
        #expect(try tight.commit([stage("a.csv", Data(count: 10))]).map(\.name) == ["a-2.csv"])
        #expect(tight.list().map(\.name) == ["a-2.csv"])
    }

    @Test func aFailedCommitStillLeavesAnUnusedNameFree() throws {
        _ = try store.commit([stage("a.csv", Data(count: 600))])
        #expect(throws: AttachmentReject.projectFull) { try store.commit([stage("b.csv", Data(count: 600))]) }
        #expect(try store.commit([stage("b.csv", Data(count: 10))]).map(\.name) == ["b.csv"])
    }
}
