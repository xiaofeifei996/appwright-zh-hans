import Testing
import Foundation
@testable import EditRunKit

private func makeProject() throws -> (ProjectStore, Project, AgentSnapshotStore) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapshotTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    return (store, project, AgentSnapshotStore(store: store, projectID: project.id))
}

private func contents(_ store: ProjectStore, _ project: Project) throws -> [String: String] {
    let order = try store.load(project.id).fileOrder
    return Dictionary(uniqueKeysWithValues: try order.map { ($0, try store.read(file: $0, in: project.id)) })
}

@Suite struct AgentSnapshotStoreTests {
    @Test func restoreBringsBackContentsAndFileOrderAfterEditsAddsAndDeletes() throws {
        let (store, project, snapshots) = try makeProject()
        _ = try store.addFile(project.id, name: "Extra.swift", contents: "extra")
        _ = try store.reorderFiles(projectID: project.id, order: ["Extra.swift", "ContentView.swift", "App.swift"])
        let before = try store.load(project.id)
        let beforeContents = try contents(store, before)

        try snapshots.take(n: 1)
        try store.write(file: "ContentView.swift", contents: "changed", in: project.id)
        _ = try store.addFile(project.id, name: "Brand.swift", contents: "new")
        _ = try store.deleteFile(project.id, name: "Extra.swift")

        let restored = try snapshots.restoreLatest()
        #expect(restored == before.fileOrder)
        let after = try store.load(project.id)
        #expect(after.fileOrder == before.fileOrder)
        #expect(try contents(store, after) == beforeContents)
        #expect(!FileManager.default.fileExists(atPath: store.directory(project.id).appendingPathComponent("Brand.swift").path))
        #expect(snapshots.latest() == nil)
    }

    @Test func pruneKeepsTheMostRecentSnapshots() throws {
        let (_, _, snapshots) = try makeProject()
        for n in 1...7 { try snapshots.take(n: n) }
        try snapshots.prune(keepAgent: 5)
        #expect(snapshots.available() == [3, 4, 5, 6, 7])
        #expect(snapshots.latest() == 7)
    }

    @Test func consecutiveUndosStepBackOneAtATimeThenRefuse() throws {
        let (store, project, snapshots) = try makeProject()
        for n in 1...5 {
            try snapshots.take(n: n)
            try store.write(file: "App.swift", contents: "v\(n)", in: project.id)
        }
        for n in stride(from: 5, through: 1, by: -1) {
            _ = try snapshots.restoreLatest()
            let expected = n == 1 ? try #require(ProjectTemplate.blank.files.first { $0.name == "App.swift" }).contents : "v\(n - 1)"
            #expect(try store.read(file: "App.swift", in: project.id) == expected)
        }
        #expect(throws: AgentSnapshotError.nothingToUndo) { try snapshots.restoreLatest() }
    }

    @Test func aTamperedOrderFileIsRejectedAndChangesNothing() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        let orderURL = store.directory(project.id).appendingPathComponent("agent/snapshots/1/order.json")
        try Data(#"["../x.swift","App.swift"]"#.utf8).write(to: orderURL)
        try store.write(file: "App.swift", contents: "edited", in: project.id)
        #expect(throws: (any Error).self) { try snapshots.restoreLatest() }
        #expect(try store.read(file: "App.swift", in: project.id) == "edited")
        #expect(!FileManager.default.fileExists(atPath: store.root.appendingPathComponent("x.swift").path))
    }

    @Test func aLeftoverTempDirectoryIsIgnoredAndCleanedUp() throws {
        let (store, project, snapshots) = try makeProject()
        let tmp = store.directory(project.id).appendingPathComponent("agent/snapshots/.tmp-9")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        #expect(snapshots.latest() == nil)
        try snapshots.take(n: 1)
        #expect(!FileManager.default.fileExists(atPath: tmp.path))
        #expect(snapshots.available() == [1])
    }

    @Test func takingTheSameNumberAgainReplacesTheSnapshot() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try store.write(file: "App.swift", contents: "second", in: project.id)
        try snapshots.take(n: 1)
        try store.write(file: "App.swift", contents: "third", in: project.id)
        _ = try snapshots.restoreLatest()
        #expect(try store.read(file: "App.swift", in: project.id) == "second")
    }

    @Test func restoringAfterACaseOnlyRenameKeepsTheFileAndTheSavedCasing() throws {
        let (store, project, snapshots) = try makeProject()
        let original = try store.read(file: "ContentView.swift", in: project.id)
        try snapshots.take(n: 1)
        _ = try store.deleteFile(project.id, name: "ContentView.swift")
        _ = try store.addFile(project.id, name: "contentview.swift", contents: "// lower")
        try snapshots.restoreLatest()
        #expect(try swiftNamesOnDisk(store, project) == ["App.swift", "ContentView.swift"])
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift"])
        #expect(try store.read(file: "ContentView.swift", in: project.id) == original)
    }

    @Test func removeOneDeletesOnlyThatSnapshot() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try snapshots.take(n: 2)
        try snapshots.remove(n: 2)
        #expect(snapshots.available() == [1])
        try snapshots.remove(n: 9) // absent: nothing to do
    }

    @Test func removeAllClearsEverySnapshot() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try snapshots.take(n: 2)
        try snapshots.removeAll()
        #expect(snapshots.latest() == nil)
        #expect(throws: AgentSnapshotError.nothingToUndo) { try snapshots.restoreLatest() }
    }

    @Test func snapshotsNeverReachTheBuildInputs() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift"])
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("Dest-\(UUID().uuidString)")
        #expect(try store.snapshotSources(of: project.id, to: dest).count == 2)
    }
}

private func swiftNamesOnDisk(_ store: ProjectStore, _ project: Project) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: store.directory(project.id).path)
        .filter { $0.hasSuffix(".swift") }.sorted()
}

@Suite struct ReplaceSourcesTests {
    @Test func aNameDifferingOnlyInCaseTakesTheRequestedCasingAndIsNotDeleted() throws {
        let (store, project, _) = try makeProject()
        try store.replaceSources(of: project.id, with: [("app.swift", "lower"), ("ContentView.swift", "c")])
        #expect(try swiftNamesOnDisk(store, project) == ["ContentView.swift", "app.swift"])
        #expect(try store.read(file: "app.swift", in: project.id) == "lower")
        #expect(try store.load(project.id).fileOrder == ["app.swift", "ContentView.swift"])
    }

    @Test func writesRemovesAndReordersWithTheManifestLast() throws {
        let (store, project, _) = try makeProject()
        let updated = try store.replaceSources(of: project.id, with: [("B.swift", "b"), ("App.swift", "a")])
        #expect(updated.fileOrder == ["B.swift", "App.swift"])
        #expect(try store.load(project.id).fileOrder == ["B.swift", "App.swift"])
        #expect(try store.read(file: "B.swift", in: project.id) == "b")
        #expect(!FileManager.default.fileExists(atPath: store.directory(project.id).appendingPathComponent("ContentView.swift").path))
    }

    @Test(arguments: ["../x.swift", "a/b.swift", ".hidden.swift", "x.txt", ".swift"])
    func invalidNamesAreRejectedBeforeAnythingIsWritten(_ name: String) throws {
        let (store, project, _) = try makeProject()
        #expect(throws: ProjectStoreError.self) {
            try store.replaceSources(of: project.id, with: [("App.swift", "changed"), (name, "x")])
        }
        #expect(try store.read(file: "App.swift", in: project.id) != "changed")
    }

    @Test func duplicateNamesAreRejected() throws {
        let (store, project, _) = try makeProject()
        #expect(throws: ProjectStoreError.self) {
            try store.replaceSources(of: project.id, with: [("A.swift", "1"), ("a.swift", "2")])
        }
    }
}
