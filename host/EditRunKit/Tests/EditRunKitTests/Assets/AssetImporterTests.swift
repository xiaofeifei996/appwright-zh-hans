import Testing
import Foundation
@testable import EditRunKit

@Suite struct AssetImporterTests {
    private let root: URL
    private let assets: ProjectAssetStore
    private let staging: URL
    private let attachments: ProjectAttachmentStore
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1])

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("importer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        assets = ProjectAssetStore(directory: root.appendingPathComponent("Assets"), tempDirectory: root.appendingPathComponent(".tmp"))
        staging = root.appendingPathComponent("staging")
        attachments = ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"))
    }

    private func stage(_ name: String, _ data: Data) throws -> StagedAttachment {
        let src = root.appendingPathComponent("src-\(UUID().uuidString)")
        try data.write(to: src)
        return try attachments.stage(from: src, originalName: name, into: staging).get()
    }

    private func importAsset(_ staged: StagedAttachment, swift: [String] = ["App.swift"]) -> Result<String, AssetImportError> {
        AssetImporter.importAsset(staged: staged, into: assets, swiftFiles: swift)
    }

    @Test func importsUnderASanitizedNameAndMovesTheFile() throws {
        let staged = try stage("IMG 0001.PNG", Self.png)
        #expect(try importAsset(staged).get() == "IMG_0001.png")
        #expect(try assets.read(name: "IMG_0001.png", limit: 100) == Self.png)
        #expect(!FileManager.default.fileExists(atPath: staged.url.path), "the staged file moved")
    }

    @Test func aClashingNameGetsASuffixAndNeverOverwrites() throws {
        try assets.write(name: "data.json", data: Data("old".utf8))
        let name = try importAsset(stage("data.json", Data("new".utf8))).get()
        #expect(name == "data-2.json")
        #expect(try assets.read(name: "data.json", limit: 10) == Data("old".utf8))
        #expect(try assets.read(name: "data-2.json", limit: 10) == Data("new".utf8))
    }

    @Test func aCaseOnlyClashAlsoGetsASuffix() throws {
        try assets.write(name: "Photo.png", data: Self.png)
        #expect(try importAsset(stage("photo.png", Self.png)).get() == "photo-2.png")
    }

    @Test func overTheAssetQuotaIsRefusedAndTheFileStaysStaged() throws {
        try assets.write(name: "filler.csv", data: Data())
        let handle = try FileHandle(forWritingTo: assets.directory.appendingPathComponent("filler.csv"))
        try handle.truncate(atOffset: UInt64(AssetLimits.projectBytes - 5))
        try handle.close()
        let staged = try stage("data.json", Data(count: 10))
        #expect(importAsset(staged) == .failure(.assetsFull))
        #expect(FileManager.default.fileExists(atPath: staged.url.path))
        #expect(assets.list().map(\.name) == ["filler.csv"])
    }

    @Test func aFileWhoseBytesDontMatchItsExtensionIsRejected() throws {
        let src = root.appendingPathComponent("liar")
        try Data([0xFF, 0xD8, 0xFF, 0, 0]).write(to: src)
        let staged = StagedAttachment(url: src, originalName: "a.png", kind: .image, bytes: 5)
        #expect(importAsset(staged) == .failure(.rejected(.contentMismatch("a PNG"))))
        #expect(assets.list().isEmpty)
    }

    @Test func anUnsupportedTypeIsRejected() throws {
        let src = root.appendingPathComponent("x")
        try Data("x".utf8).write(to: src)
        let staged = StagedAttachment(url: src, originalName: "x.exe", kind: .text, bytes: 1)
        #expect(importAsset(staged) == .failure(.rejected(.unsupportedType("exe"))))
    }

    @Test func everyFailureHasAOneLineReason() {
        for failure in [AssetImportError.assetsFull, .rejected(.unreadable), .failed("disk")] {
            #expect(!failure.reason.isEmpty && !failure.reason.contains("\n"))
        }
    }

    @Test func aStagedSymlinkIsRefusedAndNothingIsImported() throws {
        let staged = try stage("note.txt", Data("hi".utf8))
        let outside = root.appendingPathComponent("outside-\(UUID().uuidString).txt")
        try Data("private".utf8).write(to: outside)
        try FileManager.default.removeItem(at: staged.url)
        try FileManager.default.createSymbolicLink(at: staged.url, withDestinationURL: outside)
        #expect(importAsset(staged) == .failure(.rejected(.unreadable)))
        #expect(assets.list().isEmpty)
    }

    @Test func theQuotaUsesTheRealStagedSizeNotTheRecordedOne() throws {
        let staged = try stage("a.csv", Data(count: 10))
        try Data(count: AssetLimits.downloadBytes + 1).write(to: staged.url)  // `bytes` still says 10
        #expect(importAsset(staged) == .failure(.rejected(.tooLarge(AssetLimits.downloadBytes + 1))))
        #expect(assets.list().isEmpty)
    }
}
