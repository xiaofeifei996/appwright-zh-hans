import Testing
import Foundation
@testable import EditRunKit

private func makeProject() throws -> (ProjectStore, Project, AgentSnapshotStore) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CheckpointTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    return (store, project, AgentSnapshotStore(store: store, projectID: project.id, now: { Date(timeIntervalSince1970: 1_000) }))
}

private func snapshotDir(_ store: ProjectStore, _ project: Project) -> URL {
    store.directory(project.id).appendingPathComponent("agent/snapshots")
}

private func projectCheckpointDir(_ store: ProjectStore, _ project: Project) -> URL {
    store.directory(project.id).appendingPathComponent("agent/checkpoints")
}

/// The ids `take(n:kind:)` returns for project-level checkpoints: the folder number `n` as `-(n + 1)`.
private func projectID(_ n: Int) -> Int { -(n + 1) }

private func assetNames(_ store: ProjectStore, _ project: Project) -> [String] {
    store.assetStore(for: project.id).list().map(\.name)
}

@Suite struct CheckpointMetaTests {
    @Test func metaRoundTripsAndListsNewestFirst() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 1, kind: .agent, label: "Add a counter")
        try snapshots.take(n: 2, kind: .manual, label: "Before refactor")
        try snapshots.take(n: 3, kind: .beforeRestore, label: "Before restoring 'x'")
        let list = snapshots.list()
        // Equal dates: the project-level ones first (newest number first), then the chat's.
        #expect(list.map(\.id) == [projectID(3), projectID(2), 1])
        #expect(list.map(\.meta.kind) == [.beforeRestore, .manual, .agent])
        #expect(list.map(\.meta.label) == ["Before restoring 'x'", "Before refactor", "Add a counter"])
        #expect(list.allSatisfy { $0.meta.date == Date(timeIntervalSince1970: 1_000) })
    }

    @Test func aLegacyDirectoryWithoutMetaCountsAsAnAgentCheckpoint() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 4)
        try FileManager.default.removeItem(at: snapshotDir(store, project).appendingPathComponent("4/meta.json"))
        let entry = try #require(snapshots.list().first)
        #expect(entry.id == 4 && entry.meta.kind == .agent && entry.meta.label.isEmpty)
        #expect(snapshots.latestAgent() == 4)
    }

    @Test func anAgentLabelIsCutTo60Characters() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 1, kind: .agent, label: String(repeating: "x", count: 100))
        #expect(snapshots.list().first?.meta.label.count == 60)
    }

    @Test func takeNextUsesTheHighestIDPlusOne() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 7)
        #expect(try snapshots.takeNext(kind: .agent, label: "a") == 8)
        #expect(snapshots.available() == [7, 8])
        try snapshots.take(n: 4, kind: .manual, label: "m")
        #expect(try snapshots.takeNext(kind: .manual, label: "m2") == projectID(5), "project numbers count on their own")
    }

    @Test func undoTargetsTheLatestAgentCheckpointNotAManualOne() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1, kind: .agent, label: "req")
        try store.write(file: "App.swift", contents: "after agent", in: project.id)
        try snapshots.take(n: 2, kind: .manual, label: "mine")
        try snapshots.restoreLatest()
        #expect(try store.read(file: "App.swift", in: project.id) == ProjectTemplate.blank.files[0].contents)
        #expect(snapshots.available().isEmpty && snapshots.list().map(\.meta.kind) == [.manual],
                "undo consumes the agent checkpoint and leaves the manual one")
    }
}

@Suite struct CheckpointContentTests {
    @Test func assetsRoundTripBytesNamesAndDeletions() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "keep.json", data: Data("original".utf8))
        try assets.write(name: "gone.txt", data: Data("will be deleted".utf8))
        try snapshots.take(n: 1)
        try assets.write(name: "keep.json", data: Data("changed".utf8))
        try assets.delete(name: "gone.txt")
        try assets.write(name: "added.txt", data: Data("new".utf8))

        try snapshots.restoreLatest()
        #expect(assetNames(store, project) == ["gone.txt", "keep.json"])
        #expect(try assets.read(name: "keep.json", limit: 100) == Data("original".utf8))
        #expect(try assets.read(name: "gone.txt", limit: 100) == Data("will be deleted".utf8))
        #expect(try store.load(project.id).assetOrder == ["gone.txt", "keep.json"])
    }

    @Test func takingACheckpointWorksWithNestedAssetsAndRestoreBringsTheTreeBack() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "top.json", data: Data("t".utf8))
        try assets.write(name: "Sounds/click.caf", data: Data("c1".utf8))
        try assets.write(name: "a/b/c/d.txt", data: Data("deep".utf8))
        try assets.createFolder("Empty/Inner")
        try snapshots.take(n: 1)
        try assets.write(name: "Sounds/click.caf", data: Data("c2".utf8))
        try assets.deleteFolder("a")
        try assets.deleteFolder("Empty")
        try assets.write(name: "Sounds/new.caf", data: Data("n".utf8))

        try snapshots.restoreLatest()
        #expect(assetNames(store, project) == ["Sounds/click.caf", "a/b/c/d.txt", "top.json"])
        #expect(try assets.read(name: "Sounds/click.caf", limit: 10) == Data("c1".utf8))
        #expect(try assets.read(name: "a/b/c/d.txt", limit: 10) == Data("deep".utf8))
        #expect(assets.folders() == ["Empty", "Empty/Inner", "Sounds", "a", "a/b", "a/b/c"])
        #expect(try store.load(project.id).assetOrder == ["Sounds/click.caf", "a/b/c/d.txt", "top.json"])
    }

    @Test func restoreRemovesFoldersThatWereNotInTheCheckpoint() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "keep.txt", data: Data("k".utf8))
        try snapshots.take(n: 1)
        try assets.write(name: "NewFolder/x.txt", data: Data("x".utf8))
        try assets.createFolder("EmptyNew")
        try snapshots.restoreLatest()
        #expect(assetNames(store, project) == ["keep.txt"])
        #expect(assets.folders().isEmpty)
    }

    @Test func aNestedSymlinkOrTooDeepTreeMakesTakeThrowAndLeavesNoTempDirectory() throws {
        for kind in ["file link", "folder link", "too deep"] {
            let (store, project, snapshots) = try makeProject()
            let assets = store.assetStore(for: project.id)
            let fm = FileManager.default
            try assets.write(name: "Sounds/real.txt", data: Data("x".utf8))
            switch kind {
            case "file link":
                try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("Sounds/link.txt"),
                                          withDestinationURL: assets.directory.appendingPathComponent("Sounds/real.txt"))
            case "folder link":
                try fm.createSymbolicLink(at: assets.directory.appendingPathComponent("Sounds/dir"),
                                          withDestinationURL: URL(fileURLWithPath: "/etc"))
            default:
                try fm.createDirectory(at: assets.directory.appendingPathComponent("a/b/c/d"), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: assets.directory.appendingPathComponent("a/b/c/d/e.txt"))
            }
            #expect(throws: (any Error).self, "\(kind)") { try snapshots.take(n: 1) }
            let leftovers = (try? fm.contentsOfDirectory(atPath: snapshotDir(store, project).path)) ?? []
            #expect(leftovers.isEmpty, "\(kind)")
        }
    }

    @Test func aCheckpointHoldingASymlinkIsNotRestored() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "Sounds/real.txt", data: Data("x".utf8))
        try snapshots.take(n: 1)
        try assets.write(name: "later.txt", data: Data("later".utf8))
        try FileManager.default.createSymbolicLink(at: snapshotDir(store, project).appendingPathComponent("1/Assets/Sounds/link.txt"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: (any Error).self) { try snapshots.restoreLatest() }
        #expect(assetNames(store, project) == ["Sounds/real.txt", "later.txt"], "a refused restore changes nothing")
    }

    @Test func anUnreadableCheckpointFolderRefusesTheRestoreAndKeepsTheLiveAssets() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "Sounds/click.caf", data: Data("c".utf8))
        try assets.write(name: "a/b/deep.txt", data: Data("d".utf8))
        try snapshots.take(n: 1)
        try assets.write(name: "later.txt", data: Data("later".utf8))
        let locked = snapshotDir(store, project).appendingPathComponent("1/Assets/a/b")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try snapshots.restoreLatest() }
        #expect(assetNames(store, project) == ["Sounds/click.caf", "a/b/deep.txt", "later.txt"], "a refused restore changes nothing")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: store.directory(project.id).path)
        #expect(!siblings.contains { $0.hasPrefix("Assets.restore-") }, "the staging copy is cleaned up")
    }

    @Test func anUnreadableLiveAssetFolderMakesTheCheckpointFailInsteadOfSkippingFiles() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "Sounds/click.caf", data: Data("c".utf8))
        let locked = assets.directory.appendingPathComponent("Sounds")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try snapshots.take(n: 1) }
    }

    @Test func restoringACheckpointTakenWithNoAssetsRemovesLaterAssets() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try store.assetStore(for: project.id).write(name: "later.txt", data: Data("x".utf8))
        try snapshots.restoreLatest()
        #expect(assetNames(store, project).isEmpty)
    }

    @Test func packagesResolvedRoundTrips() throws {
        let (store, project, snapshots) = try makeProject()
        let url = store.directory(project.id).appendingPathComponent("Packages.resolved")
        try Data("pins-v1".utf8).write(to: url)
        try snapshots.take(n: 1)
        try Data("pins-v2".utf8).write(to: url)
        try snapshots.restoreLatest()
        #expect(try Data(contentsOf: url) == Data("pins-v1".utf8))
    }

    @Test func aPackagesResolvedAddedAfterTheCheckpointIsRemovedOnRestore() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        let url = store.directory(project.id).appendingPathComponent("Packages.resolved")
        try Data("pins".utf8).write(to: url)
        try snapshots.restoreLatest()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aSymlinkInAssetsMakesTakeThrowAndLeavesNoTempDirectory() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "real.txt", data: Data("x".utf8))
        try FileManager.default.createSymbolicLink(at: assets.directory.appendingPathComponent("link.txt"),
                                                   withDestinationURL: assets.directory.appendingPathComponent("real.txt"))
        #expect(throws: (any Error).self) { try snapshots.take(n: 1) }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: snapshotDir(store, project).path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func aLegacyCheckpointRestoreLeavesAssetsAndPackagesAlone() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try FileManager.default.removeItem(at: snapshotDir(store, project).appendingPathComponent("1/meta.json"))
        try store.assetStore(for: project.id).write(name: "later.txt", data: Data("x".utf8))
        try snapshots.restoreLatest()
        #expect(assetNames(store, project) == ["later.txt"], "a checkpoint that never recorded assets doesn't delete them")
    }
}

@Suite struct CheckpointPruneTests {
    @Test func thirtyOneAgentCheckpointsPruneToThirtyAndKeepEveryManualOne() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 100, kind: .manual, label: "m1")
        try snapshots.take(n: 101, kind: .beforeRestore, label: "b1")
        for n in 1...31 { try snapshots.take(n: n, kind: .agent, label: "a\(n)") }
        try snapshots.prune()
        let kept = snapshots.list()
        #expect(kept.filter { $0.meta.kind == .agent }.count == 30)
        #expect(!snapshots.available().contains(1) && snapshots.available().contains(2))
        #expect(kept.filter { $0.meta.kind != .agent }.map(\.id).sorted() == [projectID(101), projectID(100)])
    }

    @Test func twentyOneManualOrBeforeRestoreCheckpointsPruneToTwentyAndKeepEveryAgentOne() throws {
        let (_, _, snapshots) = try makeProject()
        for n in 1...3 { try snapshots.take(n: n, kind: .agent, label: "a") }
        for n in 10...30 { try snapshots.take(n: n, kind: n.isMultiple(of: 2) ? .manual : .beforeRestore, label: "x\(n)") }
        try snapshots.prune()
        let others = snapshots.list().filter { $0.meta.kind != .agent }
        #expect(others.count == 20)
        #expect(!snapshots.list().contains { $0.id == projectID(10) }, "the oldest of the shared group goes")
        #expect(snapshots.list().filter { $0.meta.kind == .agent }.count == 3)
    }

    @Test func aProtectedCheckpointSurvivesPruning() throws {
        let (_, _, snapshots) = try makeProject()
        for n in 1...21 { try snapshots.take(n: n, kind: .manual, label: "m") }
        try snapshots.prune(protecting: [projectID(1)])
        #expect(snapshots.list().contains { $0.id == projectID(1) })
    }
}

@Suite struct CheckpointRestoreTests {
    @Test func restoringKeepsTheCheckpointAndTakesOneBeforeRestoreWithThePreRestoreFiles() throws {
        let (store, project, snapshots) = try makeProject()
        try store.write(file: "App.swift", contents: "v1", in: project.id)
        let id = try snapshots.takeNext(kind: .manual, label: "Good state")
        try store.write(file: "App.swift", contents: "v2", in: project.id)

        let result = try snapshots.restore(id: id)
        #expect(try store.read(file: "App.swift", in: project.id) == "v1")
        #expect(result.label == "Good state")
        #expect(snapshots.list().contains { $0.id == id }, "restoring doesn't delete the checkpoint")
        let before = snapshots.list().filter { $0.meta.kind == .beforeRestore }
        #expect(before.count == 1 && before[0].id == result.beforeRestoreID)
        #expect(before[0].meta.label == "Before restoring 'Good state'")
    }

    @Test func restoringTheBeforeRestoreCheckpointUndoesTheRestore() throws {
        let (store, project, snapshots) = try makeProject()
        try store.write(file: "App.swift", contents: "v1", in: project.id)
        let id = try snapshots.takeNext(kind: .manual, label: "old")
        try store.write(file: "App.swift", contents: "v2", in: project.id)
        let result = try snapshots.restore(id: id)
        _ = try snapshots.restore(id: try #require(result.beforeRestoreID))
        #expect(try store.read(file: "App.swift", in: project.id) == "v2")
    }

    @Test func aCorruptCheckpointIsRejectedBeforeAnythingChangesAndTakesNoBeforeRestore() throws {
        let (store, project, snapshots) = try makeProject()
        let id = try snapshots.takeNext(kind: .manual, label: "bad")
        try Data(#"["../x.swift"]"#.utf8).write(to: projectCheckpointDir(store, project).appendingPathComponent("\(-(id + 1))/order.json"))
        try store.write(file: "App.swift", contents: "edited", in: project.id)
        #expect(throws: (any Error).self) { try snapshots.restore(id: id) }
        #expect(try store.read(file: "App.swift", in: project.id) == "edited")
        #expect(snapshots.list().filter { $0.meta.kind == .beforeRestore }.isEmpty)
    }

    @Test func restoringAnUnknownIDThrows() throws {
        let (_, _, snapshots) = try makeProject()
        #expect(throws: AgentSnapshotError.notFound(99)) { try snapshots.restore(id: 99) }
    }

    @Test func diffCountCountsChangedAddedAndRemovedSourcesAssetsAndPackages() throws {
        let (store, project, snapshots) = try makeProject()
        let id = try snapshots.takeNext(kind: .manual, label: "base")
        #expect(try snapshots.diffCount(id: id) == 0)
        try store.write(file: "App.swift", contents: "changed", in: project.id)              // changed
        _ = try store.addFile(project.id, name: "New.swift", contents: "n")                    // added
        _ = try store.deleteFile(project.id, name: "ContentView.swift")                        // removed
        try store.assetStore(for: project.id).write(name: "a.txt", data: Data("a".utf8))      // asset added
        try Data("p".utf8).write(to: store.directory(project.id).appendingPathComponent("Packages.resolved"))
        #expect(try snapshots.diffCount(id: id) == 5)
    }

    @Test func diffCountSeesNestedAssetChanges() throws {
        let (store, project, snapshots) = try makeProject()
        let assets = store.assetStore(for: project.id)
        try assets.write(name: "Sounds/a.caf", data: Data("a".utf8))
        try assets.write(name: "Sounds/b.caf", data: Data("b".utf8))
        try assets.write(name: "Gone/g.txt", data: Data("g".utf8))
        let id = try snapshots.takeNext(kind: .manual, label: "base")
        #expect(try snapshots.diffCount(id: id) == 0)
        try assets.write(name: "Sounds/a.caf", data: Data("A".utf8))   // changed
        try assets.delete(name: "Sounds/b.caf")                         // removed
        try assets.deleteFolder("Gone")                                 // removed (one file)
        try assets.write(name: "x/y/new.txt", data: Data("n".utf8))    // added
        try assets.createFolder("EmptyNew")                             // an empty folder counts once
        #expect(try snapshots.diffCount(id: id) == 5)
    }

    @Test func existingUndoStillConsumesTheLatestSnapshot() throws {
        let (store, project, snapshots) = try makeProject()
        try snapshots.take(n: 1)
        try store.write(file: "App.swift", contents: "x", in: project.id)
        try snapshots.restoreLatest()
        #expect(snapshots.available().isEmpty)
        #expect(snapshots.list().filter { $0.meta.kind == .beforeRestore }.isEmpty, "undo takes no beforeRestore checkpoint")
    }
}

@Suite struct CheckpointDeleteTests {
    @Test func aManualCheckpointCanBeDeleted() throws {
        let (_, _, snapshots) = try makeProject()
        let id = try snapshots.takeNext(kind: .manual, label: "m")
        try snapshots.delete(id: id)
        #expect(snapshots.list().isEmpty)
    }

    @Test func anAgentOrBeforeRestoreCheckpointCannotBeDeleted() throws {
        let (_, _, snapshots) = try makeProject()
        try snapshots.take(n: 1, kind: .agent, label: "a")
        try snapshots.take(n: 2, kind: .beforeRestore, label: "b")
        #expect(throws: AgentSnapshotError.notDeletable(1)) { try snapshots.delete(id: 1) }
        #expect(throws: AgentSnapshotError.notDeletable(projectID(2))) { try snapshots.delete(id: projectID(2)) }
        #expect(snapshots.list().count == 2)
    }
}
