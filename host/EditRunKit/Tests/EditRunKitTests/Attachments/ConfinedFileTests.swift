import Foundation
import Testing
@testable import EditRunKit

@Suite struct ConfinedFileTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("confined-\(UUID().uuidString)")
    private let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("shot.png"))
    }

    private func write(_ text: String, to relative: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(relative))
    }

    @Test func aRegularFileUnderRealDirectoriesIsRead() throws {
        try write("hello", to: "a/b/tree.txt")
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "tree.txt"], maxBytes: 100) == Data("hello".utf8))
    }

    @Test func aFolderIsListedWithEachEntrysKind() throws {
        try write("x", to: "a/b/one.json")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b/link.json"),
                                                   withDestinationURL: outside.appendingPathComponent("shot.png"))
        let entries = try #require(ConfinedFile.entries(under: root, path: ["a", "b"]))
        #expect(Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.isRegular) }) == ["one.json": true, "link.json": false])
    }

    @Test func aSymlinkedFolderIsNotListed() throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("a/b"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b"), withDestinationURL: outside)
        #expect(ConfinedFile.entries(under: root, path: ["a", "b"]) == nil)
    }

    @Test func aSymlinkedFileIsRefused() throws {
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b/shot.png"),
                                                   withDestinationURL: outside.appendingPathComponent("shot.png"))
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "shot.png"], maxBytes: 100) == nil)
    }

    @Test func aSymlinkedDirectoryOnTheWayIsRefused() throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("a/b"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b"), withDestinationURL: outside)
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "shot.png"], maxBytes: 100) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aFifoIsRefusedWithoutBlocking() throws {
        #expect(mkfifo(root.appendingPathComponent("a/b/tree.txt").path, 0o644) == 0)
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "tree.txt"], maxBytes: 100) == nil)
    }

    @Test func aDirectoryInPlaceOfTheFileIsRefused() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a/b/tree.txt"), withIntermediateDirectories: false)
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "tree.txt"], maxBytes: 100) == nil)
    }

    @Test func aFileOverTheBoundIsRefusedAndOneAtTheBoundIsRead() throws {
        try write(String(repeating: "x", count: 10), to: "a/b/tree.txt")
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "tree.txt"], maxBytes: 9) == nil)
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "tree.txt"], maxBytes: 10)?.count == 10)
    }

    @Test func aMissingFileAndAnEmptyFileGiveNothing() throws {
        try write("", to: "a/b/empty.txt")
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "nope.txt"], maxBytes: 100) == nil)
        #expect(ConfinedFile.read(under: root, path: ["a", "b", "empty.txt"], maxBytes: 100) == nil)
    }

    @Test func pathComponentsThatEscapeAreRefused() throws {
        try write("hello", to: "a/b/tree.txt")
        for bad in [["a", "..", "a", "b", "tree.txt"], ["a/b", "tree.txt"], [".", "a", "b", "tree.txt"], ["a", "", "tree.txt"], []] {
            #expect(ConfinedFile.read(under: root, path: bad, maxBytes: 100) == nil, "\(bad)")
        }
    }

    @Test func anEmptyFileIsCreatedUnderRealDirectories() throws {
        #expect(ConfinedFile.createEmpty(under: root, path: ["a", "b", "req-1"]))
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("a/b/req-1").path)
        #expect(attributes[.size] as? Int == 0)
    }

    @Test func creatingAFileThatExistsOrIsALinkIsRefused() throws {
        try write("x", to: "a/b/req-1")
        #expect(!ConfinedFile.createEmpty(under: root, path: ["a", "b", "req-1"]))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b/req-2"),
                                                   withDestinationURL: outside.appendingPathComponent("planted"))
        #expect(!ConfinedFile.createEmpty(under: root, path: ["a", "b", "req-2"]))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("planted").path))
    }

    /// The guest may scan the folder at any moment: the file appears whole under its name, or not at all.
    @Test func anAtomicCreateLeavesOnlyTheWholeFile() throws {
        #expect(ConfinedFile.createAtomically(under: root, path: ["a", "b", "req-1.act"], contents: Data("[steps]".utf8)))
        #expect(try String(contentsOf: root.appendingPathComponent("a/b/req-1.act"), encoding: .utf8) == "[steps]")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("a/b").path) == ["req-1.act"])
    }

    @Test func anAtomicCreateNeverReplacesWhatIsThereAndLeavesNoTemporaryFile() throws {
        try write("planted", to: "a/b/req-1.act")
        #expect(!ConfinedFile.createAtomically(under: root, path: ["a", "b", "req-1.act"], contents: Data("[steps]".utf8)))
        #expect(try String(contentsOf: root.appendingPathComponent("a/b/req-1.act"), encoding: .utf8) == "planted")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b/req-2.act"),
                                                   withDestinationURL: outside.appendingPathComponent("planted"))
        #expect(!ConfinedFile.createAtomically(under: root, path: ["a", "b", "req-2.act"], contents: Data("[steps]".utf8)))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("planted").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("a/b").path).sorted() == ["req-1.act", "req-2.act"])
        #expect(!ConfinedFile.createAtomically(under: root, path: ["link", "req-3.act"], contents: Data()))
    }

    @Test func creatingThroughASymlinkedDirectoryIsRefused() throws {
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        #expect(!ConfinedFile.createEmpty(under: root, path: ["link", "req-1"]))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("req-1").path))
    }

    @Test func aRegularFileIsRemovedAndNothingElse() throws {
        try write("x", to: "a/b/req-1")
        #expect(ConfinedFile.removeRegular(under: root, path: ["a", "b", "req-1"]))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("a/b/req-1").path))
    }

    @Test func aDirectoryOfTheSameNameIsLeftAloneWithItsContents() throws {
        let planted = root.appendingPathComponent("a/b/req-1.png")
        try FileManager.default.createDirectory(at: planted.appendingPathComponent("deep/er"), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: planted.appendingPathComponent("deep/er/file"))
        #expect(!ConfinedFile.removeRegular(under: root, path: ["a", "b", "req-1.png"]))
        #expect(FileManager.default.fileExists(atPath: planted.appendingPathComponent("deep/er/file").path))
    }

    @Test func aSymlinkIsLeftAloneAndItsTargetUntouched() throws {
        let target = outside.appendingPathComponent("shot.png")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/b/req-1.png"), withDestinationURL: target)
        #expect(!ConfinedFile.removeRegular(under: root, path: ["a", "b", "req-1.png"]))
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test func removingThroughASymlinkedDirectoryIsRefused() throws {
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        #expect(!ConfinedFile.removeRegular(under: root, path: ["link", "shot.png"]))
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("shot.png").path))
    }

    @Test func removingAMissingFileIsFalse() {
        #expect(!ConfinedFile.removeRegular(under: root, path: ["a", "b", "nope"]))
    }

    @Test func theCaptureFolderIsFoundInsideItsContainer() {
        let container = URL(fileURLWithPath: "/x/Data/Application/U")
        let directory = GuestCaptureLocation.directory(container: container, runId: "R1")
        let split = GuestCaptureLocation.split(captureDirectory: directory)
        #expect(split?.container.path == container.path)
        #expect(split?.path == ["Library", "Logs", "Appwright", "R1"])
        #expect(GuestCaptureLocation.split(captureDirectory: URL(fileURLWithPath: "/somewhere/else")) == nil)
    }
}
