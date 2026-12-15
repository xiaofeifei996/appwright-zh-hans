import Testing
import Foundation
@testable import EditRunKit

func makeAssetStore() throws -> (ProjectStore, Project, ProjectAssetStore) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AssetStoreTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "A")
    return (store, project, store.assetStore(for: project.id))
}

@Suite struct ProjectAssetStoreTests {
    @Test func aManifestWithoutAssetOrderDecodesWithNoAssets() throws {
        let json = """
        {"id":"ABCDEF01-0000-0000-0000-000000000000","name":"Old","displayName":"Old","bundleID":"b","fileOrder":["App.swift"]}
        """
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.assetOrder == [])
    }

    @Test func assetOrderRoundTrips() throws {
        let project = Project(id: UUID(), name: "N", displayName: "N", bundleID: "b", fileOrder: [], assetOrder: ["b.png", "a.json"])
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(back.assetOrder == ["b.png", "a.json"])
    }

    @Test func writeThenListReturnsSizesAndKinds() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "data.json", data: Data("{}".utf8))
        try assets.write(name: "photo.png", data: Data(count: 300))
        #expect(assets.list() == [ProjectAsset(name: "data.json", bytes: 2, kind: .text),
                                  ProjectAsset(name: "photo.png", bytes: 300, kind: .image)])
        #expect(assets.totalBytes() == 302)
    }

    @Test func writingTheSameNameReplacesTheContent() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data("one".utf8))
        try assets.write(name: "a.txt", data: Data("three".utf8))
        #expect(try assets.read(name: "a.txt", limit: 100) == Data("three".utf8))
        #expect(assets.list().count == 1)
    }

    @Test func readIsCappedAtTheLimit() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.csv", data: Data(count: 100))
        #expect(try assets.read(name: "a.csv", limit: 10).count == 10)
    }

    @Test func deleteRemovesTheFileAndTheOrderEntry() throws {
        let (store, project, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data("x".utf8))
        #expect(try store.load(project.id).assetOrder == ["a.txt"])
        try assets.delete(name: "a.txt")
        #expect(assets.list().isEmpty)
        #expect(try store.load(project.id).assetOrder == [])
    }

    @Test func aFileDroppedIntoAssetsOutOfBandAppearsAfterLoad() throws {
        let (store, project, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data("x".utf8))
        let dir = store.directory(project.id).appendingPathComponent("Assets")
        try Data("y".utf8).write(to: dir.appendingPathComponent("b.txt"))
        #expect(try store.load(project.id).assetOrder == ["a.txt", "b.txt"])
    }

    @Test func aStaleLeftoverTempFileIsPurgedOnLoad() throws {
        let (store, project, assets) = try makeAssetStore()
        let temp = try assets.makeTempFile()
        try Data("partial".utf8).write(to: temp)
        let stale = Date().addingTimeInterval(-ProjectAssetStore.staleTempAge - 60)
        try FileManager.default.setAttributes([.modificationDate: stale], ofItemAtPath: temp.path)
        _ = try store.load(project.id)
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test func commitMovesATempFileIntoAssetsReplacingAnExistingOne() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data("old".utf8))
        let temp = try assets.makeTempFile()
        try Data("new".utf8).write(to: temp)
        try assets.commit(temp: temp, as: "a.txt")
        #expect(try assets.read(name: "a.txt", limit: 10) == Data("new".utf8))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test func swiftListingIgnoresTheAssetsFolder() throws {
        let (store, project, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data("x".utf8))
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift"])
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        #expect(try store.snapshotSources(of: project.id, to: snapshot).count == 2)
    }

    @Test func loadingAProjectKeepsAFreshTempFileButSweepsAStaleOne() throws {
        let clock = Date(timeIntervalSince1970: 2_000_000)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AssetStoreTests-\(UUID().uuidString)")
        let store = ProjectStore(root: root, now: { clock })
        let project = try store.create(name: "A")
        let assets = store.assetStore(for: project.id)
        let live = try assets.makeTempFile()
        let dead = try assets.makeTempFile()
        let aboutToExpire = try assets.makeTempFile()
        let age = ProjectAssetStore.staleTempAge
        for (file, secondsOld) in [(live, 5.0), (dead, age + 1), (aboutToExpire, age - 1)] {
            try FileManager.default.setAttributes([.modificationDate: clock.addingTimeInterval(-secondsOld)], ofItemAtPath: file.path)
        }
        _ = try store.load(project.id)
        #expect(FileManager.default.fileExists(atPath: live.path))
        #expect(FileManager.default.fileExists(atPath: aboutToExpire.path))
        #expect(!FileManager.default.fileExists(atPath: dead.path))
    }

    @Test func aDownloadInFlightSurvivesAProjectLoadAndCanStillCommit() throws {
        let (store, project, assets) = try makeAssetStore()
        let temp = try assets.makeTempFile()
        try Data("partial".utf8).write(to: temp)
        _ = try store.load(project.id)
        try assets.commit(temp: temp, as: "a.txt")
        #expect(try assets.read(name: "a.txt", limit: 10) == Data("partial".utf8))
    }

    // MARK: Folders

    private func exists(_ assets: ProjectAssetStore, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: assets.directory.appendingPathComponent(path).path)
    }

    @Test func listReturnsRelativePathsRecursively() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "top.json", data: Data("{}".utf8))
        try assets.write(name: "Sounds/click.caf", data: Data(count: 5))
        try assets.write(name: "a/b/c/d.txt", data: Data(count: 3))
        #expect(assets.list().map(\.name) == ["Sounds/click.caf", "a/b/c/d.txt", "top.json"])
        #expect(assets.list().first { $0.name == "Sounds/click.caf" } == ProjectAsset(name: "Sounds/click.caf", bytes: 5, kind: .audio))
    }

    @Test func foldersIncludesEmptyOnes() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.createFolder("Empty/Inner")
        try assets.write(name: "Sounds/click.caf", data: Data(count: 1))
        #expect(assets.folders() == ["Empty", "Empty/Inner", "Sounds"])
        #expect(assets.list().map(\.name) == ["Sounds/click.caf"])
    }

    @Test func listSkipsSymlinksHiddenAndTooDeep() throws {
        let (_, _, assets) = try makeAssetStore()
        let fm = FileManager.default
        try assets.write(name: "ok/a.txt", data: Data("x".utf8))
        let outside = fm.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))
        try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("linkdir"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("link.txt"), withDestinationURL: outside.appendingPathComponent("s.txt"))
        try fm.createDirectory(at: assets.directory.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data("h".utf8).write(to: assets.directory.appendingPathComponent(".hidden/h.txt"))
        try Data("h".utf8).write(to: assets.directory.appendingPathComponent(".dot.txt"))
        let deep = assets.directory.appendingPathComponent("a/b/c/d")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: deep.appendingPathComponent("e.txt"))
        try Data("bad".utf8).write(to: assets.directory.appendingPathComponent("ok/bad name.txt"))
        try Data("bad".utf8).write(to: assets.directory.appendingPathComponent("ok/x.exe"))
        defer { try? fm.removeItem(at: outside) }
        #expect(assets.list().map(\.name) == ["ok/a.txt"])
        #expect(assets.folders() == ["a", "a/b", "a/b/c", "a/b/c/d", "ok"])
        #expect(assets.totalBytes() == 1)
    }

    @Test func writeCreatesFolders() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/c.json", data: Data("{}".utf8))
        #expect(exists(assets, "a/b/c.json"))
        #expect(try assets.read(name: "a/b/c.json", limit: 10) == Data("{}".utf8))
    }

    @Test func commitCreatesFoldersAndReplaces() throws {
        let (_, _, assets) = try makeAssetStore()
        let first = try assets.makeTempFile()
        try Data("one".utf8).write(to: first)
        try assets.commit(temp: first, as: "Decks/deck.json")
        let second = try assets.makeTempFile()
        try Data("two".utf8).write(to: second)
        try assets.commit(temp: second, as: "Decks/deck.json")
        #expect(try assets.read(name: "Decks/deck.json", limit: 10) == Data("two".utf8))
    }

    @Test func deletingLastFileRemovesFolder() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/c.txt", data: Data("x".utf8))
        try assets.delete(name: "a/b/c.txt")
        #expect(!exists(assets, "a"))
        #expect(exists(assets, ""))
    }

    @Test func deleteKeepsNonEmptyParent() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/c.txt", data: Data("x".utf8))
        try assets.write(name: "a/keep.txt", data: Data("x".utf8))
        try assets.delete(name: "a/b/c.txt")
        #expect(!exists(assets, "a/b"))
        #expect(exists(assets, "a/keep.txt"))
    }

    @Test func deleteFolderRemovesItRecursivelyAndPrunesEmptyParents() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/c.txt", data: Data("x".utf8))
        try assets.write(name: "a/b/d/e.txt", data: Data("x".utf8))
        try assets.deleteFolder("a/b")
        #expect(!exists(assets, "a"))
        #expect(throws: ProjectAssetError.notFound("a/b")) { try assets.deleteFolder("a/b") }
    }

    @Test func moveFileAndFolder() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/x.png", data: Data(count: 4))
        try assets.write(name: "a/sub/y.json", data: Data("{}".utf8))
        try assets.move(from: "a/x.png", to: "b/z.png")
        #expect(assets.list().map(\.name) == ["a/sub/y.json", "b/z.png"])
        try assets.move(from: "a", to: "c/d")
        #expect(assets.list().map(\.name) == ["b/z.png", "c/d/sub/y.json"])
        #expect(!exists(assets, "a"))
    }

    @Test func moveToRootRenamesAndPrunesTheOldFolder() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/x.png", data: Data(count: 4))
        try assets.move(from: "a/x.png", to: "y.png")
        #expect(assets.list().map(\.name) == ["y.png"])
        #expect(!exists(assets, "a"))
    }

    @Test func moveRejectsCaseClash() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.png", data: Data(count: 1))
        try assets.write(name: "b.png", data: Data(count: 2))
        try assets.write(name: "Sounds/s.caf", data: Data(count: 1))
        try assets.write(name: "x/other.txt", data: Data("o".utf8))
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a.png", to: "B.PNG") }
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "x", to: "sounds") }
        // Destination folder spelled differently from the existing one.
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a.png", to: "sounds/a.png") }
        #expect(assets.list().map(\.name) == ["Sounds/s.caf", "a.png", "b.png", "x/other.txt"])
    }

    @Test func moveRejectsAnExistingDestination() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.png", data: Data(count: 1))
        try assets.write(name: "b.png", data: Data(count: 2))
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a.png", to: "b.png") }
        #expect(try assets.read(name: "b.png", limit: 10).count == 2)
    }

    @Test func moveAllowsACaseOnlyRename() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "photo.png", data: Data(count: 3))
        try assets.move(from: "photo.png", to: "Photo.png")
        #expect(assets.list().map(\.name) == ["Photo.png"])
        try assets.write(name: "dir/a.txt", data: Data("x".utf8))
        try assets.move(from: "dir", to: "Dir")
        #expect(assets.list().map(\.name) == ["Dir/a.txt", "Photo.png"])
    }

    @Test func moveRejectsIntoOwnDescendant() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/x.png", data: Data(count: 1))
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a", to: "a/b/a") }
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a", to: "A/c") }
        #expect(assets.list().map(\.name) == ["a/b/x.png"])
    }

    @Test func moveRejectsWhenTheSubtreeWouldPassFourLevels() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a/b/c.txt", data: Data("x".utf8))
        try assets.write(name: "p/q/r/s.txt", data: Data("x".utf8))
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a", to: "p/q/a") }
        #expect(assets.list().map(\.name) == ["a/b/c.txt", "p/q/r/s.txt"])
    }

    @Test func moveRejectsAFileGivenAnUnknownExtension() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.png", data: Data(count: 1))
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "a.png", to: "a.exe") }
    }

    @Test func moveOfAMissingSourceIsNotFound() throws {
        let (_, _, assets) = try makeAssetStore()
        #expect(throws: ProjectAssetError.notFound("nope.png")) { try assets.move(from: "nope.png", to: "x.png") }
    }

    @Test func traversalAndBadComponentsAreRefusedByEveryOperation() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "ok.txt", data: Data("x".utf8))
        for bad in ["../x.txt", "a/../x.txt", "/x.txt", "a//x.txt", ".hidden/x.txt", "a/b/c/d/e.txt", ""] {
            #expect(throws: ProjectAssetError.self, "write \(bad)") { try assets.write(name: bad, data: Data()) }
            #expect(throws: ProjectAssetError.self, "read \(bad)") { _ = try assets.read(name: bad, limit: 1) }
            #expect(throws: ProjectAssetError.self, "delete \(bad)") { try assets.delete(name: bad) }
            #expect(throws: ProjectAssetError.self, "folder \(bad)") { try assets.createFolder(bad) }
            #expect(throws: ProjectAssetError.self, "deleteFolder \(bad)") { try assets.deleteFolder(bad) }
            #expect(throws: ProjectAssetError.self, "move from \(bad)") { try assets.move(from: bad, to: "z.txt") }
            #expect(throws: ProjectAssetError.self, "move to \(bad)") { try assets.move(from: "ok.txt", to: bad) }
        }
        #expect(assets.list().map(\.name) == ["ok.txt"])
    }

    @Test func nothingFollowsASymlinkedFolderOrFile() throws {
        let (_, _, assets) = try makeAssetStore()
        let fm = FileManager.default
        let outside = fm.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))
        try fm.createDirectory(at: assets.directory, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("file.txt"), withDestinationURL: outside.appendingPathComponent("s.txt"))
        #expect(throws: ProjectAssetError.self) { try assets.write(name: "link/new.txt", data: Data("pwn".utf8)) }
        #expect(throws: ProjectAssetError.self) { _ = try assets.read(name: "link/s.txt", limit: 100) }
        #expect(throws: ProjectAssetError.self) { _ = try assets.read(name: "file.txt", limit: 100) }
        #expect(throws: ProjectAssetError.self) { try assets.write(name: "file.txt", data: Data("pwn".utf8)) }
        #expect(throws: ProjectAssetError.self) { try assets.delete(name: "link/s.txt") }
        #expect(throws: ProjectAssetError.self) { try assets.createFolder("link/sub") }
        #expect(throws: ProjectAssetError.self) { try assets.deleteFolder("link") }
        #expect(throws: ProjectAssetError.self) { try assets.move(from: "link", to: "moved") }
        let temp = try assets.makeTempFile()
        #expect(throws: ProjectAssetError.self) { try assets.commit(temp: temp, as: "link/c.txt") }
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent("new.txt").path))
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent("c.txt").path))
        #expect(try Data(contentsOf: outside.appendingPathComponent("s.txt")) == Data("secret".utf8))
    }

    @Test func totalBytesCountsNestedFiles() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.write(name: "a.txt", data: Data(count: 10))
        try assets.write(name: "d/e/b.txt", data: Data(count: 20))
        #expect(assets.totalBytes() == 30)
    }

    @Test func createFolderMakesAnEmptyFolderAndIsIdempotent() throws {
        let (_, _, assets) = try makeAssetStore()
        try assets.createFolder("Sounds")
        try assets.createFolder("Sounds")
        #expect(assets.folders() == ["Sounds"])
    }
}
