import Testing
import Foundation
@testable import EditRunKit

private struct NoBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

private struct Fixture {
    let exec: ProjectToolExecutor
    let assets: ProjectAssetStore
    let attachments: ProjectAttachmentStore
    let scratch: URL

    init() throws {
        let (store, project, assets) = try makeAssetStore()
        self.assets = assets
        attachments = store.attachmentStore(for: project.id)
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("att-exec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        exec = ProjectToolExecutor(store: store, projectID: project.id, builder: NoBuilder(), isKnownSymbol: { _ in true })
    }

    @discardableResult
    func attach(_ name: String, _ data: Data) throws -> AttachmentRef {
        let src = scratch.appendingPathComponent(UUID().uuidString)
        try data.write(to: src)
        return try attachments.commit([StagedAttachment(url: src, originalName: name, kind: AssetKind(fileName: name)!, bytes: data.count)])[0]
    }
}

@Suite struct ProjectToolExecutorAttachmentTests {
    // MARK: add_to_app

    @Test func addToAppCopiesTheAttachmentIntoAssetsAndLeavesTheOriginal() async throws {
        let f = try Fixture()
        try f.attach("data.json", Data(#"{"a":1}"#.utf8))
        let out = await f.exec.run(.addToApp(attachment: "data.json", as: nil))
        #expect(!out.isError)
        #expect(out.effect == .addedToApp(attachment: "data.json", asset: "data.json", bytes: 7))
        #expect(try f.assets.read(name: "data.json", limit: 100) == Data(#"{"a":1}"#.utf8))
        #expect(f.attachments.list().map(\.name) == ["data.json"], "the attachment itself stays")
    }

    @Test func theTextTellsTheModelHowToLoadIt() async throws {
        let f = try Fixture()
        try f.attach("data.json", Data("{}".utf8))
        let out = await f.exec.run(.addToApp(attachment: "data.json", as: nil))
        #expect(out.text.contains("Bundle.main"))
    }

    @Test func asRenamesTheCopy() async throws {
        let f = try Fixture()
        try f.attach("IMG_0001.png", pngHeader)
        let out = await f.exec.run(.addToApp(attachment: "IMG_0001.png", as: "logo.png"))
        #expect(!out.isError)
        #expect(out.effect == .addedToApp(attachment: "IMG_0001.png", asset: "logo.png", bytes: pngHeader.count))
        #expect(f.assets.list().map(\.name) == ["logo.png"])
    }

    @Test func addToAppAsPath() async throws {
        let f = try Fixture()
        try f.attach("IMG_0001.png", pngHeader)
        let out = await f.exec.run(.addToApp(attachment: "IMG_0001.png", as: "Images/Icons/logo.png"))
        #expect(!out.isError)
        #expect(out.effect == .addedToApp(attachment: "IMG_0001.png", asset: "Images/Icons/logo.png", bytes: pngHeader.count))
        #expect(f.assets.list().map(\.name) == ["Images/Icons/logo.png"])
        let bad = await f.exec.run(.addToApp(attachment: "IMG_0001.png", as: "Frameworks/logo.png"))
        #expect(bad.isError)
    }

    @Test func asMustKeepTheKindOfFile() async throws {
        let f = try Fixture()
        try f.attach("a.png", pngHeader)
        let out = await f.exec.run(.addToApp(attachment: "a.png", as: "a.json"))
        #expect(out.isError)
        #expect(f.assets.list().isEmpty)
    }

    @Test func asFollowsTheAssetNameRules() async throws {
        let f = try Fixture()
        try f.attach("a.png", pngHeader)
        let out = await f.exec.run(.addToApp(attachment: "a.png", as: "../escape.png"))
        #expect(out.isError)
        #expect(f.assets.list().isEmpty)
    }

    @Test func aMissingAttachmentIsAnErrorThatPointsToListFiles() async throws {
        let f = try Fixture()
        let out = await f.exec.run(.addToApp(attachment: "nope.png", as: nil))
        #expect(out.isError)
        #expect(out.text.contains("list_files"))
    }

    @Test func overTheAssetQuotaIsRefusedAndCopiesNothing() async throws {
        let f = try Fixture()
        // A sparse file reports its full size without writing it.
        try f.assets.write(name: "filler.csv", data: Data())
        let handle = try FileHandle(forWritingTo: f.assets.directory.appendingPathComponent("filler.csv"))
        try handle.truncate(atOffset: UInt64(AssetLimits.projectBytes - 10))
        try handle.close()
        try f.attach("data.json", Data(count: 20))
        let out = await f.exec.run(.addToApp(attachment: "data.json", as: nil))
        #expect(out.isError)
        #expect(out.effect == .none)
        #expect(f.assets.list().map(\.name) == ["filler.csv"])
    }

    @Test func aCopyOverAnExistingAssetReplacesItAndSaysSo() async throws {
        let f = try Fixture()
        try f.assets.write(name: "data.json", data: Data("old".utf8))
        try f.attach("data.json", Data("new!".utf8))
        let out = await f.exec.run(.addToApp(attachment: "data.json", as: nil))
        #expect(!out.isError)
        #expect(out.text.contains("replaced"))
        #expect(try f.assets.read(name: "data.json", limit: 100) == Data("new!".utf8))
    }

    @Test func anAssetCopyDoesNotLeaveATempFileBehind() async throws {
        let f = try Fixture()
        try f.attach("data.json", Data("{}".utf8))
        _ = await f.exec.run(.addToApp(attachment: "data.json", as: nil))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: f.assets.tempDirectory.path))?.isEmpty ?? true)
    }

    // MARK: view_attachment

    @Test func viewingAnImageReturnsItsReferenceForTheRunnerToExpand() async throws {
        let f = try Fixture()
        let ref = try f.attach("shot.png", pngHeader)
        let out = await f.exec.run(.viewAttachment(name: "shot.png"))
        #expect(!out.isError)
        #expect(out.attachment == ref)
        #expect(out.text.contains("shot.png"))
    }

    @Test func viewingATextFileReturnsItsContentAndNoReference() async throws {
        let f = try Fixture()
        try f.attach("data.csv", Data("a,b\n1,2\n".utf8))
        let out = await f.exec.run(.viewAttachment(name: "data.csv"))
        #expect(out.text == "a,b\n1,2\n")
        #expect(out.attachment == nil)
    }

    @Test func aLongTextFileIsCutAtSixtyFourKilobytesWithANote() async throws {
        let f = try Fixture()
        try f.attach("big.txt", Data(String(repeating: "x", count: 100 << 10).utf8))
        let out = await f.exec.run(.viewAttachment(name: "big.txt"))
        #expect(out.text.hasSuffix("[Truncated: showing 64 KB of 100 KB]"))
    }

    @Test func otherKindsPointToAddToApp() async throws {
        let f = try Fixture()
        try f.attach("clip.mp4", Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]))
        let out = await f.exec.run(.viewAttachment(name: "clip.mp4"))
        #expect(out.isError)
        #expect(out.text.contains("add_to_app"))
    }

    @Test func viewingIsCaseInsensitiveAndMissingNamesAreErrors() async throws {
        let f = try Fixture()
        try f.attach("Shot.png", pngHeader)
        #expect(await f.exec.run(.viewAttachment(name: "shot.PNG")).attachment?.name == "Shot.png")
        #expect(await f.exec.run(.viewAttachment(name: "nope.png")).isError)
    }

    // MARK: list_files

    @Test func listFilesShowsAnAttachmentsSection() async throws {
        let f = try Fixture()
        try f.attach("IMG_0001.png", pngHeader)
        let text = await f.exec.run(.listFiles).text
        #expect(text.contains("Attachments:\n- IMG_0001.png — 8 B, image"))
    }

    @Test func listFilesSaysWhenThereAreNoAttachments() async throws {
        let f = try Fixture()
        #expect(await f.exec.run(.listFiles).text.contains("Attachments: (none)"))
    }

    @Test func attachmentsAreNotListedAsAssets() async throws {
        let f = try Fixture()
        try f.attach("IMG_0001.png", pngHeader)
        let text = await f.exec.run(.listFiles).text
        #expect(text.contains("Assets: (no assets)"))
    }
}
