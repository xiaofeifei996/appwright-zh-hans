import Testing
import Foundation
@testable import EditRunKit

@Suite struct AssetOrganizerTests {
    private func make(swift: [String] = ["App.swift"]) throws -> (AssetOrganizer, ProjectAssetStore) {
        let (_, _, assets) = try makeAssetStore()
        return (AssetOrganizer(store: assets, swiftFiles: swift, executableName: "MyApp"), assets)
    }

    private func fail(_ result: Result<some Any, ToolInputError>) -> String? {
        if case .failure(let error) = result { error.message } else { nil }
    }

    @Test func createFolderAtRootAndInsideAFolder() throws {
        let (organizer, assets) = try make()
        #expect(try organizer.createFolder(named: "Sounds", in: nil).get() == "Sounds")
        #expect(try organizer.createFolder(named: "ui", in: "Sounds").get() == "Sounds/ui")
        #expect(assets.folders() == ["Sounds", "Sounds/ui"])
    }

    @Test func createFolderRejectsBadNamesReservedAndExisting() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a.json", data: Data("{}".utf8))
        _ = try organizer.createFolder(named: "Decks", in: nil).get()
        for name in ["", "..", "a/b", ".hidden", "Frameworks", "x.bundle", "MyApp", "a.json", "decks", "bad name"] {
            #expect(fail(organizer.createFolder(named: name, in: nil)) != nil, "\(name)")
        }
        // Reserved names are fine below the top level.
        #expect(try organizer.createFolder(named: "Frameworks", in: "Decks").get() == "Decks/Frameworks")
    }

    @Test func createFolderRefusesPastFourLevels() throws {
        let (organizer, _) = try make()
        #expect(fail(organizer.createFolder(named: "e", in: "a/b/c/d")) != nil)
    }

    @Test func moveAFileIntoAFolderAndToTheRoot() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "click.caf", data: Data(count: 2))
        try assets.createFolder("Sounds")
        #expect(try organizer.move("click.caf", to: "Sounds").get() == "Sounds/click.caf")
        #expect(assets.list().map(\.name) == ["Sounds/click.caf"])
        #expect(try organizer.move("Sounds/click.caf", to: nil).get() == "click.caf")
        #expect(assets.list().map(\.name) == ["click.caf"])
    }

    @Test func moveAFolderKeepsItsContents() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a/x.png", data: Data(count: 1))
        try assets.write(name: "a/sub/y.png", data: Data(count: 1))
        try assets.createFolder("b")
        #expect(try organizer.move("a", to: "b").get() == "b/a")
        #expect(assets.list().map(\.name) == ["b/a/sub/y.png", "b/a/x.png"])
    }

    @Test func moveRefusesAClashEvenInADifferentCase() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a.png", data: Data(count: 1))
        try assets.write(name: "Sounds/A.PNG", data: Data(count: 2))
        #expect(fail(organizer.move("a.png", to: "Sounds")) != nil)
        #expect(assets.list().map(\.name) == ["Sounds/A.PNG", "a.png"])
    }

    @Test func moveRefusesIntoItselfAndBeyondFourLevels() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a/b/x.png", data: Data(count: 1))
        try assets.write(name: "p/q/r/s.png", data: Data(count: 1))
        #expect(fail(organizer.move("a", to: "a/b")) != nil)
        #expect(fail(organizer.move("a", to: "p/q")) != nil)
        #expect(assets.list().map(\.name) == ["a/b/x.png", "p/q/r/s.png"])
    }

    @Test func moveToTheRootCannotUseAReservedName() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "x/Frameworks/a.png", data: Data(count: 1))
        #expect(fail(organizer.move("x/Frameworks", to: nil)) != nil)
        #expect(assets.folders().contains("x/Frameworks"))
    }

    @Test func renameAFileKeepingItsFolder() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "Sounds/click.caf", data: Data(count: 1))
        #expect(try organizer.rename("Sounds/click.caf", to: "tap.caf").get() == "Sounds/tap.caf")
        #expect(assets.list().map(\.name) == ["Sounds/tap.caf"])
    }

    @Test func renameAFileCannotChangeItsKindOrUseABadName() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a.png", data: Data(count: 1))
        for name in ["a.exe", "a", "../a.png", "x/a.png", "a b.png", ""] {
            #expect(fail(organizer.rename("a.png", to: name)) != nil, "\(name)")
        }
        #expect(assets.list().map(\.name) == ["a.png"])
    }

    @Test func renameAFolderMovesItsContentsAndAllowsACaseOnlyChange() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "Sounds/ui/click.caf", data: Data(count: 1))
        #expect(try organizer.rename("Sounds", to: "Audio").get() == "Audio")
        #expect(assets.list().map(\.name) == ["Audio/ui/click.caf"])
        #expect(try organizer.rename("Audio", to: "audio").get() == "audio")
        #expect(assets.list().map(\.name) == ["audio/ui/click.caf"])
    }

    @Test func renameRefusesATakenNameAndReservedTopLevelName() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a.png", data: Data(count: 1))
        try assets.write(name: "b.png", data: Data(count: 1))
        try assets.write(name: "dir/c.png", data: Data(count: 1))
        #expect(fail(organizer.rename("a.png", to: "B.png")) != nil)
        #expect(fail(organizer.rename("dir", to: "Frameworks")) != nil)
        #expect(fail(organizer.rename("dir", to: "MyApp")) != nil)
        #expect(fail(organizer.rename("dir", to: "x.bundle")) != nil)
        #expect(assets.list().map(\.name).contains("dir/c.png"))
    }

    @Test func renameOfAMissingItemFails() throws {
        let (organizer, _) = try make()
        #expect(fail(organizer.rename("nope.png", to: "x.png")) != nil)
        #expect(fail(organizer.move("nope.png", to: nil)) != nil)
    }

    @Test func deleteFolderReportsHowManyFilesWentAndPrunesParents() throws {
        let (organizer, assets) = try make()
        try assets.write(name: "a/b/x.png", data: Data(count: 1))
        try assets.write(name: "a/b/c/y.png", data: Data(count: 1))
        try assets.write(name: "keep.png", data: Data(count: 1))
        #expect(try organizer.deleteFolder("a/b").get() == 2)
        #expect(assets.folders().isEmpty)
        #expect(assets.list().map(\.name) == ["keep.png"])
        #expect(fail(organizer.deleteFolder("a/b")) != nil)
        #expect(fail(organizer.deleteFolder("keep.png")) != nil)
    }
}
