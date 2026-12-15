import Foundation
import Testing
@testable import EditRunKit

/// Local file system that can be told to fail swaps and moves, to simulate a crash mid-commit.
struct FailingFileSystem: SDKFileSystem {
    let base = LocalFileSystem()
    var failSwap = false
    var failMove = false
    struct Injected: Error {}
    func fileExists(_ url: URL) -> Bool { base.fileExists(url) }
    func createDirectory(_ url: URL) throws { try base.createDirectory(url) }
    func removeItem(_ url: URL) throws { try base.removeItem(url) }
    func moveItem(_ from: URL, to: URL) throws { if failMove { throw Injected() }; try base.moveItem(from, to: to) }
    func swapItems(_ a: URL, _ b: URL) throws { if failSwap { throw Injected() }; try base.swapItems(a, b) }
    func write(_ data: Data, to url: URL) throws { try base.write(data, to: url) }
    func read(_ url: URL) throws -> Data { try base.read(url) }
    func contentsOfDirectory(_ url: URL) throws -> [URL] { try base.contentsOfDirectory(url) }
}

@Suite struct StagingAreaTests {
    private let dir: TempDir
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }
    init() throws { dir = try TempDir("staging") }

    private func area(_ version: String = "27.2", fs: any SDKFileSystem = LocalFileSystem()) -> StagingArea {
        StagingArea(sdkRoot: sdkRoot, sdkName: "iphoneos", sdkVersion: version, fileSystem: fs)
    }

    private let manifest = SDKManifest(sdkName: "iphoneos", sdkVersion: "27.2", indexSHA256: String(repeating: "a", count: 64),
                                       files: 1, installedBytes: 3)

    private func installOld(_ a: StagingArea, marker: String) throws {
        try FileManager.default.createDirectory(at: a.installURL, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: a.installURL.appendingPathComponent("marker"))
    }

    private func stageNew(_ a: StagingArea) throws {
        let staging = try a.prepare()
        try Data("new".utf8).write(to: staging.appendingPathComponent("marker"))
    }

    private func marker(_ a: StagingArea) throws -> String {
        String(decoding: try Data(contentsOf: a.installURL.appendingPathComponent("marker")), as: UTF8.self)
    }

    @Test func commitIsAtomicWhenTargetExists() throws {
        let a = area()
        try installOld(a, marker: "old")
        try stageNew(a)
        try a.commit(manifest)
        #expect(try marker(a) == "new")
        #expect(try a.installedManifest() == manifest)
        #expect(!FileManager.default.fileExists(atPath: a.stagingURL.path))
        try a.emptyTrash()
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path).sorted() == ["iphoneos-27.2"])
    }

    @Test func commitWithoutAnExistingSDKMovesStagingIntoPlace() throws {
        let a = area()
        try stageNew(a)
        try a.commit(manifest)
        #expect(try marker(a) == "new")
    }

    @Test func interruptedCommitLeavesOldSDKUsable() throws {
        var fs = FailingFileSystem()
        fs.failSwap = true
        let a = area(fs: fs)
        try installOld(a, marker: "old")
        try stageNew(a)
        try a.saveJournal(InstallJournal(completed: ["marker"]))
        #expect(throws: FailingFileSystem.Injected.self) { try a.commit(manifest) }
        #expect(try marker(a) == "old")
        #expect(try a.loadJournal() == InstallJournal(completed: ["marker"]), "a retry resumes instead of refetching")
        #expect(FileManager.default.fileExists(atPath: a.stagingURL.appendingPathComponent("marker").path), "staging kept for a retry")
    }

    @Test func journalSurvivesReopen() throws {
        let a = area()
        _ = try a.prepare()
        try a.saveJournal(InstallJournal(completed: ["usr/include/a.h", "SDKSettings.json"]))
        #expect(try area().loadJournal() == InstallJournal(completed: ["usr/include/a.h", "SDKSettings.json"]))
    }

    @Test func aMissingOrUnreadableJournalStartsEmpty() throws {
        let a = area()
        #expect(try a.loadJournal() == InstallJournal())
        let staging = try a.prepare()
        try Data("{not json".utf8).write(to: staging.appendingPathComponent(StagingArea.journalName))
        #expect(try a.loadJournal() == InstallJournal())
    }

    @Test func journalIsNotLeftInTheInstalledSDK() throws {
        let a = area()
        try stageNew(a)
        try a.saveJournal(InstallJournal(completed: ["marker"]))
        try a.commit(manifest)
        #expect(!FileManager.default.fileExists(atPath: a.installURL.appendingPathComponent(StagingArea.journalName).path))
    }

    @Test func discardRemovesStaging() throws {
        let a = area()
        try stageNew(a)
        try a.discard()
        #expect(!FileManager.default.fileExists(atPath: a.stagingURL.path))
    }

    @Test func aCommitLeavesOtherVersionsInstalledAndStaged() throws {
        let other = area("27.0")
        try installOld(other, marker: "27.0")
        let staged = area("27.1")
        _ = try staged.prepare()
        let a = area()
        try stageNew(a)
        try a.commit(manifest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path).sorted() == [".staging-iphoneos-27.1", "iphoneos-27.0", "iphoneos-27.2"])
        #expect(try marker(other) == "27.0")
    }

    @Test func insufficientStorageFailsBeforeFetching() throws {
        struct Fixed: FreeSpaceProvider { let bytes: Int; func availableBytes(at url: URL) throws -> Int { bytes } }
        #expect(throws: SDKDownloadError.insufficientStorage(needed: 150, available: 149)) {
            try StorageCheck.ensureSpace(forDownload: 100, at: sdkRoot, provider: Fixed(bytes: 149))
        }
        try StorageCheck.ensureSpace(forDownload: 100, at: sdkRoot, provider: Fixed(bytes: 150))
    }

    @Test func theLiveProviderReportsSomeSpace() throws {
        #expect(try VolumeFreeSpace().availableBytes(at: dir.url) > 0)
    }
}
