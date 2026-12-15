import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectImportReplaceTests {
    private let fx: ImportFixture
    private let original: Project

    /// A local project with the bundle ID the fixture archive carries, and its own sources, assets, pins, notes,
    /// settings and a chat.
    init() throws {
        fx = try ImportFixture(suite: "ProjectImportReplaceTests")
        let tree = ImportFixture.shareSourceTree(name: "Local")
        let staged = try ProjectImporter(store: fx.store).stage(try fx.mapping(tree), from: tree)
        guard case .created(let created) = try ProjectImporter(store: fx.store).commitNew(staged) else {
            throw ImportError.writeFailed("setup")
        }
        let id = created.id
        _ = try fx.store.replaceSources(of: id, with: [("Main.swift", "@main struct Local {}"), ("Old.swift", "// old")])
        try fx.store.assetStore(for: id).write(name: "old.json", data: Data("{\"old\":1}".utf8))
        try Data(#"{"version":1,"requirements":[],"pins":[]}"#.utf8).write(to: fx.store.directory(id).appendingPathComponent("Packages.resolved"))
        try ProjectNotes(projectDir: fx.store.directory(id)).write("local notes")
        var build = BuildSettings.default
        build.customFlags = ["LOCAL"]
        try fx.store.setBuildSettings(id, build)
        try fx.store.setAllowedDomains(id, ["local.example.com"])
        try Data("chat".utf8).write(to: fx.store.directory(id).appendingPathComponent("agent/thread.json"))
        original = try fx.store.load(id)
    }

    private func stageIncoming() throws -> StagedImport {
        let tree = ImportFixture.shareSourceTree(name: "Incoming")
        return try fx.importer.stage(try fx.mapping(tree), from: tree)
    }

    /// Every file under the project folder except checkpoints, by relative path.
    private func contents(of id: UUID) throws -> [String: Data] {
        let dir = fx.store.directory(id)
        var result: [String: Data] = [:]
        let enumerator = try #require(FileManager.default.enumerator(atPath: dir.path))
        while let path = enumerator.nextObject() as? String {
            guard !path.hasPrefix("agent/checkpoints"), !path.hasPrefix("agent/snapshots") else { continue }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(path).path, isDirectory: &isDirectory)
            if !isDirectory.boolValue { result[path] = try Data(contentsOf: dir.appendingPathComponent(path)) }
        }
        return result
    }

    @Test func replaceSwapsTheContentAndKeepsIdentityAndChats() throws {
        defer { fx.cleanUp() }
        let staged = try stageIncoming()
        let result = try fx.importer.commitReplace(staged, into: original.id)
        let project = try fx.store.load(original.id)
        #expect(project.id == original.id && project.bundleID == original.bundleID)
        #expect(project.name == "Local" && project.icon == original.icon)
        #expect(project.fileOrder == ["App.swift", "View.swift"])
        #expect(project.allowedDomains == ["api.example.com"] && project.build == .default)
        #expect(Set(fx.store.assetStore(for: original.id).list().map(\.name)) == ["data.json", "Sounds/click.json"])
        #expect(ProjectNotes(projectDir: fx.store.directory(original.id)).read() == "remember")
        #expect(try Data(contentsOf: fx.store.directory(original.id).appendingPathComponent("agent/thread.json")) == Data("chat".utf8))
        #expect(fx.store.list().projects.count == 1)
        #expect(fx.stagingContents().isEmpty)
        #expect(AgentSnapshotStore(store: fx.store, projectID: original.id).list().contains { $0.id == result.checkpointID })
    }

    @Test func restoringTheCheckpointUndoesTheReplaceExactly() throws {
        defer { fx.cleanUp() }
        let before = try contents(of: original.id)
        let result = try fx.importer.commitReplace(try stageIncoming(), into: original.id)
        _ = try AgentSnapshotStore(store: fx.store, projectID: original.id).restore(id: result.checkpointID)
        var after = try contents(of: original.id)
        // The manifest is compared as a project: its JSON is rewritten on every save.
        #expect(try fx.store.load(original.id) == original)
        after["project.json"] = before["project.json"]
        #expect(after == before)
    }

    @Test func importAsCopyLeavesTheOriginalByteIdentical() throws {
        defer { fx.cleanUp() }
        let before = try contents(of: original.id)
        let staged = try stageIncoming()
        guard case .collision = try fx.importer.commitNew(staged) else { Issue.record("expected a collision"); return }
        let copy = try fx.importer.commitCopy(staged)
        #expect(copy.id != original.id && copy.bundleID != original.bundleID)
        #expect(OrphanSweep.isProjectBundleID(copy.bundleID))
        #expect(try contents(of: original.id) == before)
        #expect(fx.store.list().projects.count == 2)
    }

    @Test func aFailureWhileSwappingAssetsRestoresTheOriginal() throws {
        defer { fx.cleanUp() }
        let before = try contents(of: original.id)
        var importer = fx.importer
        importer.replaceStepHook = { step in if step == .assets { throw CocoaError(.fileWriteUnknown) } }
        #expect(throws: (any Error).self) { try importer.commitReplace(try stageIncoming(), into: original.id) }
        var after = try contents(of: original.id)
        #expect(try fx.store.load(original.id) == original)
        after["project.json"] = before["project.json"]
        #expect(after == before)
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func aRollbackTakesNoExtraCheckpointAndRemovesTheBeforeImportOne() throws {
        defer { fx.cleanUp() }
        let snapshots = AgentSnapshotStore(store: fx.store, projectID: original.id)
        let before = snapshots.list().map(\.id)
        var importer = fx.importer
        importer.replaceStepHook = { step in if step == .packages { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(throws: ImportReplaceError.self) { try importer.commitReplace(try stageIncoming(), into: original.id) }
        #expect(snapshots.list().map(\.id) == before)
        #expect(try fx.store.load(original.id) == original)
    }

    @Test func aFailedRollbackNamesTheBeforeImportCheckpoint() throws {
        defer { fx.cleanUp() }
        let checkpoints = fx.store.directory(original.id).appendingPathComponent("agent/checkpoints")
        var importer = fx.importer
        importer.replaceStepHook = { step in
            guard step == .assets else { return }
            // Damage the checkpoint so restoring it fails too.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: checkpoints.path)) ?? [] {
                try? FileManager.default.removeItem(at: checkpoints.appendingPathComponent(name).appendingPathComponent("order.json"))
            }
            throw CocoaError(.fileWriteOutOfSpace)
        }
        do {
            _ = try importer.commitReplace(try stageIncoming(), into: original.id)
            Issue.record("expected a throw")
        } catch let error as ImportReplaceError {
            guard case .replaceFailed(_, let rollbackFailed, let checkpointID) = error else { Issue.record("\(error)"); return }
            #expect(rollbackFailed)
            let beforeImport = AgentSnapshotStore(store: fx.store, projectID: original.id).list().first { $0.meta.label == "Before import" }
            #expect(beforeImport?.id == checkpointID)
            #expect(error.localizedDescription.contains("Before import"))
        }
    }

    @Test func replaceWritesTheImportedAssetOrderAndUndoRestoresTheOldOne() throws {
        defer { fx.cleanUp() }
        let custom = ["old.json", "Sounds/click.json", "data.json"]
        try fx.store.setAssetOrder(original.id, custom)
        let tree = ImportFixture.shareSourceTree(name: "Incoming", assetOrder: ["Sounds/click.json", "data.json"])
        let result = try fx.importer.commitReplace(try fx.importer.stage(try fx.mapping(tree), from: tree), into: original.id)
        #expect(try fx.store.load(original.id).assetOrder == ["Sounds/click.json", "data.json"])
        _ = try AgentSnapshotStore(store: fx.store, projectID: original.id).restore(id: result.checkpointID)
        #expect(try fx.store.load(original.id).assetOrder == custom)
    }

    @Test func agentUndoAcrossAReplaceIsRefusedButLaterUndoWorks() throws {
        defer { fx.cleanUp() }
        let past = AgentSnapshotStore(store: fx.store, projectID: original.id, now: { Date().addingTimeInterval(-3600) })
        try past.takeNext(kind: .agent, label: "an old request")
        let result = try fx.importer.commitReplace(try stageIncoming(), into: original.id)
        let snapshots = AgentSnapshotStore(store: fx.store, projectID: original.id)
        #expect(throws: AgentSnapshotError.undoCrossesImport(beforeImportID: result.checkpointID)) { try snapshots.restoreLatest() }
        #expect(AgentSnapshotError.undoCrossesImport(beforeImportID: result.checkpointID).localizedDescription.contains("Before import"))
        #expect(try fx.store.load(original.id).fileOrder == ["App.swift", "View.swift"])

        let later = AgentSnapshotStore(store: fx.store, projectID: original.id, now: { Date().addingTimeInterval(3600) })
        try later.takeNext(kind: .agent, label: "a new request")
        _ = try fx.store.addFile(original.id, name: "New.swift")
        try snapshots.restoreLatest()
        #expect(try fx.store.load(original.id).fileOrder == ["App.swift", "View.swift"])
    }

    @Test func aStagedSourceThatIsNotUTF8FailsBeforeAnythingChanges() throws {
        defer { fx.cleanUp() }
        let staged = try stageIncoming()
        try Data([0xC3, 0x28]).write(to: staged.directory.appendingPathComponent("View.swift"))
        let checkpoints = AgentSnapshotStore(store: fx.store, projectID: original.id).list().map(\.id)
        #expect(throws: ImportError.unreadable("View.swift")) { try fx.importer.commitReplace(staged, into: original.id) }
        #expect(try fx.store.load(original.id) == original)
        #expect(AgentSnapshotStore(store: fx.store, projectID: original.id).list().map(\.id) == checkpoints)
    }
}
