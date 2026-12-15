import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectAttachmentStoreTests {
    private let root: URL
    private let store: ProjectAttachmentStore
    private let staging: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"))
        staging = root.appendingPathComponent("staging")
    }

    private static let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private func source(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent("src-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        return url
    }

    private func stage(_ name: String, _ data: Data) throws -> StagedAttachment {
        try store.stage(from: source(name, data), originalName: name, into: staging).get()
    }

    @Test func stagingCopiesTheFileAndReportsItsKindAndSize() throws {
        let staged = try stage("data.json", Data("{}".utf8))
        #expect(staged.kind == .text)
        #expect(staged.bytes == 2)
        #expect(try Data(contentsOf: staged.url) == Data("{}".utf8))
    }

    @Test func anElevenMegabyteFileIsRejectedWithoutBeingCopied() throws {
        let big = Data(count: (10 << 20) + 1)
        let result = try store.stage(from: source("big.csv", big), originalName: "big.csv", into: staging)
        #expect(result == .failure(.tooLarge(big.count)))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty ?? true)
    }

    @Test func aPngThatHoldsJPEGBytesIsAContentMismatch() throws {
        let result = try store.stage(from: source("a.png", Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0])),
                                     originalName: "a.png", into: staging)
        #expect(result == .failure(.contentMismatch("a PNG")))
    }

    @Test func anUnsupportedTypeIsRejected() throws {
        let result = try store.stage(from: source("x.exe", Data("x".utf8)), originalName: "x.exe", into: staging)
        #expect(result == .failure(.unsupportedType("exe")))
    }

    @Test func aMissingSourceIsUnreadable() throws {
        let result = store.stage(from: root.appendingPathComponent("nope.png"), originalName: "nope.png", into: staging)
        #expect(result == .failure(.unreadable))
    }

    @Test func commitSanitizesNamesAndListsTheFiles() throws {
        let refs = try store.commit([stage("IMG 0001.PNG", Self.pngHeader), stage("data.json", Data("[]".utf8))])
        #expect(refs.map(\.name) == ["IMG_0001.png", "data.json"])
        #expect(store.list().map(\.name) == ["IMG_0001.png", "data.json"].sorted())
        #expect(store.list().first { $0.name == "data.json" }?.kind == .text)
    }

    @Test func collisionsAcrossTwoCommitsGetSuffixes() throws {
        _ = try store.commit([stage("a.json", Data("1".utf8))])
        let second = try store.commit([stage("a.json", Data("2".utf8)), stage("A.JSON", Data("3".utf8))])
        #expect(second.map(\.name) == ["a-2.json", "A-3.json"])
        #expect(try store.read(name: "a.json", limit: 10) == Data("1".utf8))
    }

    @Test func overTheQuotaThrowsProjectFullAndMovesNothing() throws {
        let small = ProjectAttachmentStore(directory: store.directory, quota: 100)
        _ = try small.commit([stage("f.csv", Data(count: 60))])
        let before = small.list()
        #expect(throws: AttachmentReject.projectFull) {
            try small.commit([stage("g.csv", Data(count: 30)), stage("h.csv", Data(count: 11))])
        }
        #expect(small.list() == before)
    }

    @Test func exactlyTheQuotaFits() throws {
        let small = ProjectAttachmentStore(directory: store.directory, quota: 100)
        _ = try small.commit([stage("f.csv", Data(count: 60)), stage("g.csv", Data(count: 40))])
        #expect(small.totalBytes() == 100)
    }

    @Test func aFirstCommitOverTheQuotaLeavesNoFolder() throws {
        let small = ProjectAttachmentStore(directory: store.directory, quota: 10)
        #expect(throws: AttachmentReject.projectFull) { try small.commit([stage("f.csv", Data(count: 11))]) }
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    }

    @Test func theDefaultQuotaIsFiftyMegabytes() {
        #expect(store.quota == 50 << 20)
    }

    @Test func urlForRejectsNamesThatAreNotPlain() throws {
        _ = try store.commit([stage("a.png", Self.pngHeader)])
        #expect(store.url(for: "../x") == nil)
        #expect(store.url(for: "a/b.png") == nil)
        #expect(store.url(for: "missing.png") == nil)
        #expect(store.url(for: "a.png") != nil)
    }

    @Test func findIgnoresCase() throws {
        _ = try store.commit([stage("Photo.png", Self.pngHeader)])
        #expect(store.find("photo.PNG")?.name == "Photo.png")
        #expect(store.find("../Photo.png") == nil)
    }

    @Test func readReturnsAtMostTheLimit() throws {
        _ = try store.commit([stage("a.txt", Data("abcdef".utf8))])
        #expect(try store.read(name: "a.txt", limit: 3) == Data("abc".utf8))
        #expect(throws: ProjectAttachmentError.self) { try store.read(name: "nope.txt", limit: 3) }
    }

    @Test func deleteRemovesTheFile() throws {
        _ = try store.commit([stage("a.png", Self.pngHeader)])
        try store.delete(name: "a.png")
        #expect(store.list().isEmpty)
        #expect(throws: ProjectAttachmentError.self) { try store.delete(name: "a.png") }
        #expect(throws: ProjectAttachmentError.self) { try store.delete(name: "../a.png") }
    }

    @Test func attachmentsDoNotCountTowardTheAssetQuota() throws {
        let assets = ProjectAssetStore(directory: root.appendingPathComponent("Assets"),
                                       tempDirectory: root.appendingPathComponent(".tmp"))
        try assets.write(name: "keep.json", data: Data("{}".utf8))
        let before = assets.totalBytes()
        _ = try store.commit([stage("big.csv", Data(count: 1 << 20))])
        #expect(assets.totalBytes() == before)
        #expect(store.totalBytes() == 1 << 20)
    }
}
