import Testing
import Foundation
@testable import EditRunKit

private func makeStore() throws -> (ProjectStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProjectStoreTests-\(UUID().uuidString)")
    var n = 0
    let store = ProjectStore(root: root, makeUUID: {
        n += 1
        return UUID(uuidString: String(format: "ABCDEF0%d-0000-0000-0000-000000000000", n))!
    }, now: { Date(timeIntervalSince1970: 1_000) })
    return (store, root)
}

@Suite struct ProjectStoreTests {
    @Test func manifestsWithoutTheAutomaticNameFlagDecodeAsNotAutomatic() throws {
        let json = #"{"id":"ABCDEF01-0000-0000-0000-000000000000","name":"Old","displayName":"Old","bundleID":"b","fileOrder":["App.swift"]}"#
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(!project.nameIsAutomatic)
    }

    @Test func anOldProjectKeepsItsNameWhenTheAgentProposesOne() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Old")
        let manifest = root.appendingPathComponent(p.id.uuidString).appendingPathComponent("project.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        object["nameIsAutomatic"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        #expect(try !store.applyAgentName(p.id, "Fresh"))
        #expect(try store.load(p.id).name == "Old")
    }

    @Test func agentNameReplacesAnAutomaticNameOnceAndSurvivesReload() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Finger Painting", isAutomaticName: true)
        #expect(try store.applyAgentName(p.id, "Fingerpaint"))
        #expect(try store.load(p.id).displayName == "Fingerpaint")
        #expect(try !store.applyAgentName(p.id, "Other"))
        #expect(try store.load(p.id).name == "Fingerpaint")
    }

    @Test func aUserRenameStopsTheAgentFromNamingTheApp() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Finger Painting", isAutomaticName: true)
        _ = try store.rename(p.id, to: "Kid Art")
        #expect(try !store.applyAgentName(p.id, "Fingerpaint"))
        #expect(try store.load(p.id).displayName == "Kid Art")
    }

    @Test func createWritesManifestAndTemplate() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "My App")
        let dir = root.appendingPathComponent(p.id.uuidString)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project.json").path))
        #expect(p.name == "My App")
        #expect(p.displayName == "My App")
        #expect(p.bundleID == "studio.blackpaw.guest.pabcdef01")
        #expect(p.fileOrder == ["App.swift", "ContentView.swift"])
        let app = try String(contentsOf: dir.appendingPathComponent("App.swift"), encoding: .utf8)
        let view = try String(contentsOf: dir.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        #expect(app.contains("@main") && app.contains(": App"))
        #expect(view.contains("@State") && view.contains("ContentView"))
    }

    @Test func listSortsByNameAndReportsSkippedDirectories() throws {
        let (store, root) = try makeStore()
        _ = try store.create(name: "Zed")
        _ = try store.create(name: "alpha")
        let bad = root.appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try "nope".write(to: bad.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
        let missing = root.appendingPathComponent("missing")
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        let result = store.list()
        #expect(result.projects.map(\.name) == ["alpha", "Zed"])
        #expect(Set(result.skipped.map(\.lastPathComponent)) == ["corrupt", "missing"])
    }

    @Test func renameKeepsIdentityAndRejectsEmpty() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "One")
        let r = try store.rename(p.id, to: "  Two ")
        #expect(r.id == p.id && r.bundleID == p.bundleID)
        #expect(r.name == "Two")
        #expect(try store.load(p.id).name == "Two")
        #expect(throws: ProjectStoreError.self) { try store.rename(p.id, to: "   ") }
        #expect(throws: ProjectStoreError.self) { try store.create(name: "\n") }
    }

    @Test func deleteRemovesDirectory() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Gone")
        try store.delete(p.id)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(p.id.uuidString).path))
    }

    @Test func fileOperationsKeepOrderInSync() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Files")
        let dir = root.appendingPathComponent(p.id.uuidString)
        var q = try store.addFile(p.id, name: "Model.swift")
        #expect(q.fileOrder == ["App.swift", "ContentView.swift", "Model.swift"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Model.swift").path))
        q = try store.renameFile(p.id, from: "Model.swift", to: "Data.swift")
        #expect(q.fileOrder == ["App.swift", "ContentView.swift", "Data.swift"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Model.swift").path))
        q = try store.deleteFile(p.id, name: "Data.swift")
        #expect(q.fileOrder == ["App.swift", "ContentView.swift"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Data.swift").path))
    }

    @Test(arguments: ["Foo.txt", "a/b.swift", "..swift", ".hidden.swift", "x\u{7}.swift", "../x.swift", "", ".swift"])
    func rejectsBadFileNames(name: String) throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Bad")
        #expect(throws: ProjectStoreError.self) { try store.addFile(p.id, name: name) }
    }

    @Test func rejectsCaseInsensitiveDuplicates() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Dup")
        #expect(throws: ProjectStoreError.self) { try store.addFile(p.id, name: "app.swift") }
        #expect(throws: ProjectStoreError.self) { try store.renameFile(p.id, from: "ContentView.swift", to: "APP.swift") }
    }

    @Test func reorderFilesPersistsNewOrder() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Reorder")
        _ = try store.addFile(p.id, name: "Model.swift")
        let q = try store.reorderFiles(projectID: p.id, order: ["Model.swift", "ContentView.swift", "App.swift"])
        #expect(q.fileOrder == ["Model.swift", "ContentView.swift", "App.swift"])
        #expect(try store.load(p.id).fileOrder == q.fileOrder)
    }

    @Test(arguments: [
        ["App.swift"],                                        // missing a file
        ["App.swift", "ContentView.swift", "Extra.swift"],    // unknown file
        ["App.swift", "App.swift"],                           // duplicate replacing a file
        ["App.swift", "ContentView.swift", "App.swift"],      // duplicate on top of all files
        [],
    ])
    func reorderFilesRejectsNonPermutations(order: [String]) throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Reject")
        #expect(throws: ProjectStoreError.self) { try store.reorderFiles(projectID: p.id, order: order) }
        #expect(try store.load(p.id).fileOrder == ["App.swift", "ContentView.swift"])
    }

    @Test func deletingLastFileIsAllowed() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Empty")
        _ = try store.deleteFile(p.id, name: "App.swift")
        let q = try store.deleteFile(p.id, name: "ContentView.swift")
        #expect(q.fileOrder.isEmpty)
    }

    @Test func loadReconcilesDiskAndOrder() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Rec")
        let dir = root.appendingPathComponent(p.id.uuidString)
        try "x".write(to: dir.appendingPathComponent("Extra.swift"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("ContentView.swift"))
        let q = try store.load(p.id)
        #expect(q.fileOrder == ["App.swift", "Extra.swift"])
    }

    @Test func writeIsAtomicAndSnapshotFollowsOrder() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Snap")
        try store.write(file: "ContentView.swift", contents: "// edited", in: p.id)
        #expect(try store.read(file: "ContentView.swift", in: p.id) == "// edited")
        let dir = root.appendingPathComponent(p.id.uuidString)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(Set(leftovers) == ["project.json", "App.swift", "ContentView.swift"])
        #expect(throws: ProjectStoreError.self) { try store.write(file: "../evil.swift", contents: "", in: p.id) }

        let dest = root.appendingPathComponent("snapshot")
        let files = try store.snapshotSources(of: p.id, to: dest)
        #expect(files.map(\.lastPathComponent) == ["App.swift", "ContentView.swift"])
        #expect(try String(contentsOf: dest.appendingPathComponent("ContentView.swift"), encoding: .utf8) == "// edited")
    }

    @Test func lastBuildRoundTripsAndIsIgnoredByListAndReconcile() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Build")
        #expect(try store.lastBuild(p.id) == nil)
        let record = LastBuild(succeeded: true, finishedAt: Date(timeIntervalSince1970: 5), summary: "ok")
        try store.saveLastBuild(record, for: p.id)
        #expect(try store.lastBuild(p.id) == record)
        #expect(store.list().projects.count == 1)
        #expect(try store.load(p.id).fileOrder == ["App.swift", "ContentView.swift"])
    }

    @Test func createWritesDerivedIcon() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Weather")
        #expect(p.icon == AppIcon.derived(from: "Weather"))
        let json = try String(contentsOf: root.appendingPathComponent(p.id.uuidString).appendingPathComponent("project.json"), encoding: .utf8)
        #expect(json.contains("\"icon\""))
    }

    @Test func legacyManifestWithoutIconLoadsDerivedIcon() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Legacy")
        let url = root.appendingPathComponent(p.id.uuidString).appendingPathComponent("project.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["icon"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let loaded = try store.load(p.id)
        #expect(loaded.icon == AppIcon.derived(from: "Legacy"))
        #expect(store.list().projects.first?.icon == AppIcon.derived(from: "Legacy"))
    }

    @Test func iconSurvivesSetRenameAndAddFile() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Icon")
        let icon = AppIcon(symbol: "star.fill", tint: .pink)
        #expect(try store.setIcon(p.id, icon).icon == icon)
        _ = try store.rename(p.id, to: "Renamed")
        _ = try store.addFile(p.id, name: "Model.swift")
        #expect(try store.load(p.id).icon == icon)
    }

    @Test func setIconOnMissingProjectThrows() throws {
        let (store, _) = try makeStore()
        #expect(throws: (any Error).self) { try store.setIcon(UUID(), AppIcon(symbol: "x", tint: .red)) }
    }

    @Test func lastLaunchRoundTripsAndMissingReadsNil() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "Launch")
        #expect(store.lastLaunch(p.id) == nil)
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        try store.saveLastLaunch(p.id, at: at)
        #expect(store.lastLaunch(p.id) == at)
        #expect(try store.load(p.id).fileOrder == ["App.swift", "ContentView.swift"])
    }

    @Test func corruptLastLaunchReadsNil() throws {
        let (store, root) = try makeStore()
        let p = try store.create(name: "Corrupt")
        try "nope".write(to: root.appendingPathComponent(p.id.uuidString).appendingPathComponent("last-launch.json"),
                         atomically: true, encoding: .utf8)
        #expect(store.lastLaunch(p.id) == nil)
    }

    @Test func missingProjectsFolderIsNoProjectsNotAFailure() throws {
        let (store, _) = try makeStore()   // root is never created
        let listing = store.list()
        #expect(listing.projects.isEmpty && listing.skipped.isEmpty)
        #expect(listing.readError == nil)
        #expect(listing.isRootMissing)
    }

    @Test func anEmptyProjectsFolderIsNotMissing() throws {
        let (store, root) = try makeStore()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(!store.list().isRootMissing)
    }

    @Test func unreadableProjectsFolderIsReportedNotTreatedAsEmpty() throws {
        let (store, root) = try makeStore()
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "a file where the folder should be".write(to: root, atomically: true, encoding: .utf8)
        let listing = store.list()
        #expect(listing.projects.isEmpty)
        #expect(listing.readError != nil)
    }

    @Test func oldFlatProjectLoadsUnchanged() throws {
        let (store, root) = try makeStore()
        let id = "ABCDEF09-0000-0000-0000-000000000000"
        let dir = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try Data("import SwiftUI\n".utf8).write(to: dir.appendingPathComponent("App.swift"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("Assets/b.txt"))
        try Data("y".utf8).write(to: dir.appendingPathComponent("Assets/a.json"))
        let manifest = #"{"id":"\#(id)","name":"Old","displayName":"Old","bundleID":"b","fileOrder":["App.swift"],"assetOrder":["b.txt","gone.png"]}"#
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("project.json"))
        let project = try store.load(UUID(uuidString: id)!)
        #expect(project.assetOrder == ["b.txt", "a.json"])
    }

    @Test func assetOrderKeepsNestedPaths() throws {
        let (store, _) = try makeStore()
        let p = try store.create(name: "A")
        let assets = store.assetStore(for: p.id)
        try assets.write(name: "z.txt", data: Data("x".utf8))
        try assets.write(name: "Sounds/click.caf", data: Data("x".utf8))
        #expect(try store.load(p.id).assetOrder == ["Sounds/click.caf", "z.txt"])
        // A saved order is kept, nested entries that vanished are dropped, new ones are appended.
        try assets.delete(name: "Sounds/click.caf")
        try assets.write(name: "Decks/d.json", data: Data("x".utf8))
        #expect(try store.load(p.id).assetOrder == ["z.txt", "Decks/d.json"])
    }
}
