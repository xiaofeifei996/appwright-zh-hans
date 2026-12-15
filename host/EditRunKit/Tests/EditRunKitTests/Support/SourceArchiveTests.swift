import Testing
import Foundation
@testable import EditRunKit

@Suite struct SourceArchiveTests {
    private struct Fixture {
        let store: ProjectStore
        let project: Project
        var dir: URL { store.directory(project.id) }
    }

    /// A project with everything the archive must leave out: chats, checkpoints, attachments, build records, a bundle ID and domains.
    private func makeFixture(name: String = "Weather Card") throws -> Fixture {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("SourceArchive-\(UUID().uuidString)"))
        var project = try store.create(name: name, template: .list)
        project = try store.approveDomain("api.example.com", in: project.id)
        let dir = store.directory(project.id)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("agent/snapshots/0"), withIntermediateDirectories: true)
        try Data("chat".utf8).write(to: dir.appendingPathComponent("agent/thread.json"))
        try Data("a note".utf8).write(to: dir.appendingPathComponent("agent/notes.md"))
        try Data("snap".utf8).write(to: dir.appendingPathComponent("agent/snapshots/0/ContentView.swift"))
        try fm.createDirectory(at: dir.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
        try Data("shot".utf8).write(to: dir.appendingPathComponent("Attachments/shot.png"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("last-launch.json"))
        try fm.createDirectory(at: dir.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try Data("obj".utf8).write(to: dir.appendingPathComponent(".build/x.o"))
        try Data("{\"pins\":[]}".utf8).write(to: dir.appendingPathComponent("Packages.resolved"))
        try store.assetStore(for: project.id).write(name: "logo.png", data: Data("png".utf8))
        return Fixture(store: store, project: try store.load(project.id))
    }

    private func zipPath(_ fx: Fixture) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("out-\(UUID().uuidString).zip")
    }

    @Test func includesExactlyTheSourcesAssetsPackagesNotesAndManifest() throws {
        let fx = try makeFixture()
        let paths = try SourceArchive.entries(project: fx.project, dir: fx.dir).map(\.path)
        let swift = fx.project.fileOrder.map { "Weather Card/\($0)" }
        let expected = Set(swift + [
            "Weather Card/", "Weather Card/Assets/", "Weather Card/Assets/logo.png",
            "Weather Card/Packages.resolved", "Weather Card/notes.md", "Weather Card/project.json",
        ])
        #expect(Set(paths) == expected)
        #expect(paths.count == expected.count)
    }

    @Test func theManifestIsVersionTwoWithTheProjectsFields() throws {
        let fx = try makeFixture()
        let entry = try #require(try SourceArchive.entries(project: fx.project, dir: fx.dir).first { $0.path.hasSuffix("project.json") })
        guard case .data(let data) = entry.source else { Issue.record("manifest should be in-memory"); return }
        let manifest = try JSONDecoder().decode(SharedProjectManifest.self, from: data)
        #expect(manifest == SharedProjectManifest(project: fx.project))
        #expect(manifest.formatVersion == 2)
        #expect(manifest.template == .list)
        #expect(manifest.bundleID == fx.project.bundleID)
        #expect(manifest.allowedDomains == ["api.example.com"])
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["id"] == nil && object["nameIsAutomatic"] == nil)
    }

    @Test func aProjectWithoutNotesOrPackagesOmitsThem() throws {
        let fx = try makeFixture()
        try FileManager.default.removeItem(at: fx.dir.appendingPathComponent("agent/notes.md"))
        try FileManager.default.removeItem(at: fx.dir.appendingPathComponent("Packages.resolved"))
        let paths = try SourceArchive.entries(project: fx.project, dir: fx.dir).map(\.path)
        #expect(!paths.contains { $0.hasSuffix("notes.md") || $0.hasSuffix("Packages.resolved") })
    }

    @Test func nestedAssetFoldersAreIncluded() throws {
        let fx = try makeFixture()
        let assets = fx.store.assetStore(for: fx.project.id)
        try assets.write(name: "Sounds/click.caf", data: Data("c".utf8))
        try assets.write(name: "fr.lproj/Localizable.strings", data: Data("s".utf8))
        let paths = try SourceArchive.entries(project: fx.project, dir: fx.dir).map(\.path)
        for expected in ["Weather Card/Assets/Sounds/", "Weather Card/Assets/Sounds/click.caf", "Weather Card/Assets/fr.lproj/",
                         "Weather Card/Assets/fr.lproj/Localizable.strings"] {
            #expect(paths.contains(expected), "\(expected)")
        }
    }

    @Test func aSymlinkInAssetsIsRefusedWithAPlainMessage() throws {
        let fx = try makeFixture()
        try FileManager.default.createSymbolicLink(at: fx.dir.appendingPathComponent("Assets/link.png"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        do {
            _ = try SourceArchive.entries(project: fx.project, dir: fx.dir)
            Issue.record("expected a throw")
        } catch {
            #expect(error.localizedDescription == "the project contains a symbolic link")
        }
    }

    @Test func overFiftyMegabytesIsRefused() throws {
        let fx = try makeFixture()
        let big = Data(count: 30 * 1_024 * 1_024)
        try big.write(to: fx.dir.appendingPathComponent("Assets/a.bin"))
        try big.write(to: fx.dir.appendingPathComponent("Assets/b.bin"))
        #expect(throws: (any Error).self) { try SourceArchive.write(project: fx.project, dir: fx.dir, to: zipPath(fx)) }
    }

    @Test func writtenZipIsReadableAndNamedAfterTheProject() throws {
        let fx = try makeFixture()
        let url = zipPath(fx)
        try SourceArchive.write(project: fx.project, dir: fx.dir, to: url)
        let listing = try ZipListing.paths(of: url)
        #expect(listing.contains("Weather Card/ContentView.swift") && listing.contains("Weather Card/project.json"))
        #expect(SourceArchive.fileName(for: fx.project) == "Weather Card-source.zip")
    }

    @Test func fileNameSanitizesSlashesAndColons() throws {
        var project = try makeFixture().project
        project.name = "A/B: C"
        #expect(SourceArchive.fileName(for: project) == "A-B- C-source.zip")
    }

    @Test func entriesSitUnderASanitizedFolderToo() throws {
        var fx = try makeFixture()
        var renamed = fx.project
        renamed.name = "../evil"
        fx = Fixture(store: fx.store, project: renamed)
        let paths = try SourceArchive.entries(project: renamed, dir: fx.dir).map(\.path)
        #expect(paths.allSatisfy { !$0.contains("..") && !$0.hasPrefix("/") })
    }
}

/// Reads entry names from a stored zip's central directory (the writer never compresses or uses ZIP64).
enum ZipListing {
    static func paths(of url: URL) throws -> [String] {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard let end = (0...(bytes.count - 22)).reversed().first(where: { u32($0) == 0x06054b50 }) else { return [] }
        var offset = u32(end + 16)
        var names: [String] = []
        for _ in 0..<u16(end + 10) {
            let nameLength = u16(offset + 28), extra = u16(offset + 30), comment = u16(offset + 32)
            names.append(String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self))
            offset += 46 + nameLength + extra + comment
        }
        return names
    }
}
