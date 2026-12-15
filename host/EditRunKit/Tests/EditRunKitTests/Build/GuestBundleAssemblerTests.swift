import Testing
import Foundation
@testable import EditRunKit

@Suite struct GuestBundleAssemblerTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AssemblerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes each asset under `<dir>/Assets/<path>`, as the project store lays them out.
    private func makeInputs(in dir: URL, assets: [String: Data]) throws -> (exe: URL, assets: [(path: String, url: URL)]) {
        let exe = dir.appendingPathComponent("out")
        try Data("EXE".utf8).write(to: exe)
        let root = dir.appendingPathComponent("Assets", isDirectory: true)
        let items = try assets.keys.sorted().map { path -> (path: String, url: URL) in
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try assets[path]!.write(to: url)
            return (path, url)
        }
        return (exe, items)
    }

    private let plist: [String: Any] = ["CFBundleIdentifier": "x.y", "CFBundleExecutable": "Guest"]

    @Test func assetsLandAtTheRootOfTheAppWithIdenticalBytes() throws {
        let dir = try scratch()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let inputs = try makeInputs(in: dir, assets: ["data.json": Data("{}".utf8), "tiny.png": png])
        let app = dir.appendingPathComponent("Guest.app")
        let packaged = try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                                         assets: inputs.assets, into: app)
        #expect(try Data(contentsOf: app.appendingPathComponent("tiny.png")) == png)
        #expect(try Data(contentsOf: app.appendingPathComponent("data.json")) == Data("{}".utf8))
        #expect(packaged == PackagedAssets(names: ["data.json", "tiny.png"], totalBytes: 2 + png.count))
        #expect(try Data(contentsOf: app.appendingPathComponent("Guest")) == Data("EXE".utf8))
    }

    @Test func noAssetsGivesTheBundleThePlainShape() throws {
        let dir = try scratch()
        let inputs = try makeInputs(in: dir, assets: [:])
        let app = dir.appendingPathComponent("Guest.app")
        let packaged = try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                                         assets: [], into: app)
        #expect(packaged == PackagedAssets(names: [], totalBytes: 0))
        #expect(try FileManager.default.contentsOfDirectory(atPath: app.path).sorted() == ["Guest", "Info.plist"])
        let written = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")),
                                                                 options: [], format: nil) as? [String: String]
        #expect(written == ["CFBundleIdentifier": "x.y", "CFBundleExecutable": "Guest", "CFBundleDevelopmentRegion": "en"])
        let attributes = try FileManager.default.attributesOfItem(atPath: app.appendingPathComponent("Guest").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o755)
    }

    @Test func aStaleBundleIsReplacedNotMerged() throws {
        let dir = try scratch()
        let inputs = try makeInputs(in: dir, assets: ["old.txt": Data("x".utf8)])
        let app = dir.appendingPathComponent("Guest.app")
        _ = try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist, assets: inputs.assets, into: app)
        _ = try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist, assets: [], into: app)
        #expect(!FileManager.default.fileExists(atPath: app.appendingPathComponent("old.txt").path))
    }

    @Test func anAssetCannotReplaceTheExecutableOrInfoPlist() throws {
        let dir = try scratch()
        for clash in ["Guest", "Info.plist", "_CodeSignature"] {
            let inputs = try makeInputs(in: dir, assets: [clash: Data("x".utf8)])
            #expect(throws: GuestBundleAssembler.Failure.self) {
                try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                                  assets: inputs.assets, into: dir.appendingPathComponent("G.app"))
            }
        }
    }

    @Test func copiesNestedAssetsToSameRelativePath() throws {
        let dir = try scratch()
        let inputs = try makeInputs(in: dir, assets: ["top.json": Data("t".utf8), "Sounds/click.caf": Data("c".utf8),
                                                      "a/b/c/d.txt": Data("d".utf8), "fr.lproj/Localizable.strings": Data("s".utf8)])
        let app = dir.appendingPathComponent("Guest.app")
        try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist, assets: inputs.assets, into: app)
        #expect(try Data(contentsOf: app.appendingPathComponent("Sounds/click.caf")) == Data("c".utf8))
        #expect(try Data(contentsOf: app.appendingPathComponent("a/b/c/d.txt")) == Data("d".utf8))
        #expect(try Data(contentsOf: app.appendingPathComponent("fr.lproj/Localizable.strings")) == Data("s".utf8))
        #expect(try Data(contentsOf: app.appendingPathComponent("top.json")) == Data("t".utf8))
        // Nothing is also flattened to the root.
        #expect(!FileManager.default.fileExists(atPath: app.appendingPathComponent("click.caf").path))
    }

    @Test func packagedNamesAreRelativePaths() throws {
        let dir = try scratch()
        let inputs = try makeInputs(in: dir, assets: ["z.txt": Data(count: 1), "Sounds/click.caf": Data(count: 4), "Decks/deck.json": Data(count: 2)])
        let packaged = try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                                         assets: inputs.assets, into: dir.appendingPathComponent("G.app"))
        #expect(packaged == PackagedAssets(names: ["Decks/deck.json", "Sounds/click.caf", "z.txt"], totalBytes: 7))
    }

    @Test func reservedTopLevelAssetFails() throws {
        let dir = try scratch()
        for clash in ["Frameworks/x.png", "frameworks/x.png", "Foo.bundle/x.png", "Foo.BUNDLE/a/b.png", "Guest/x.png", "info.plist", "_CodeSignature/x.png"] {
            let inputs = try makeInputs(in: dir, assets: [clash: Data("x".utf8)])
            #expect(throws: GuestBundleAssembler.Failure.self, "\(clash)") {
                try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                                  assets: inputs.assets, into: dir.appendingPathComponent("G.app"))
            }
        }
    }

    @Test func reservedNamesAreFineBelowTheTopLevel() throws {
        let dir = try scratch()
        let inputs = try makeInputs(in: dir, assets: ["Sounds/Frameworks/x.png": Data("x".utf8)])
        try GuestBundleAssembler.assemble(executable: inputs.exe, executableName: "Guest", infoPlist: plist,
                                          assets: inputs.assets, into: dir.appendingPathComponent("G.app"))
    }

    @Test func aPathThatEscapesTheBundleFailsBeforeAnythingIsWritten() throws {
        let dir = try scratch()
        let file = dir.appendingPathComponent("evil.txt")
        try Data("x".utf8).write(to: file)
        let app = dir.appendingPathComponent("G.app")
        for path in ["../evil.txt", "a/../../evil.txt", "/evil.txt", "a//b.txt", ".hidden/x.txt", "a/b/c/d/e.txt", ""] {
            #expect(throws: GuestBundleAssembler.Failure.self, "\(path)") {
                try GuestBundleAssembler.assemble(executable: file, executableName: "Guest", infoPlist: plist,
                                                  assets: [(path, file)], into: app)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }
}
