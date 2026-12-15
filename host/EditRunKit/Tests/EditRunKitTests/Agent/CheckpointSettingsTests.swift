import Testing
import Foundation
@testable import EditRunKit

@Suite struct CheckpointSettingsTests {
    private let store: ProjectStore
    private let id: UUID
    private var snapshots: AgentSnapshotStore { AgentSnapshotStore(store: store, projectID: id) }
    private var notes: ProjectNotes { ProjectNotes(projectDir: store.directory(id)) }

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("CheckpointSettingsTests-\(UUID().uuidString)"))
        id = try store.create(name: "App").id
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: store.root) }

    private func flags(_ names: [String]) -> BuildSettings {
        var build = BuildSettings.default
        build.customFlags = names
        return build
    }

    private func setState(notes text: String?, flags names: [String], domains: [String]) throws {
        if let text { try notes.write(text) } else { try notes.clear() }
        try store.setBuildSettings(id, flags(names))
        try store.setAllowedDomains(id, domains)
    }

    private func expectState(notes text: String?, flags names: [String], domains: [String]) throws {
        #expect(notes.read() == text)
        let project = try store.load(id)
        #expect(project.build == flags(names))
        #expect(project.allowedDomains == domains)
    }

    @Test func restoringASettingsCheckpointRevertsNotesBuildAndDomains() throws {
        defer { cleanUp() }
        try setState(notes: "original", flags: ["A"], domains: ["a.example.com"])
        let checkpoint = try snapshots.takeNext(kind: .manual, label: "Before import", includesSettings: true)
        try setState(notes: "imported", flags: ["B"], domains: ["b.example.com"])
        _ = try snapshots.restore(id: checkpoint)
        try expectState(notes: "original", flags: ["A"], domains: ["a.example.com"])
    }

    @Test func notesAddedAfterASettingsCheckpointAreRemovedOnRestore() throws {
        defer { cleanUp() }
        try setState(notes: nil, flags: [], domains: [])
        let checkpoint = try snapshots.takeNext(kind: .manual, label: "Before import", includesSettings: true)
        try setState(notes: "imported", flags: ["B"], domains: ["b.example.com"])
        _ = try snapshots.restore(id: checkpoint)
        try expectState(notes: nil, flags: [], domains: [])
    }

    @Test func aCheckpointWithoutSettingsLeavesThemUntouched() throws {
        defer { cleanUp() }
        try setState(notes: "original", flags: ["A"], domains: ["a.example.com"])
        let checkpoint = try snapshots.takeNext(kind: .manual, label: "Plain")
        try setState(notes: "later", flags: ["B"], domains: ["b.example.com"])
        _ = try snapshots.restore(id: checkpoint)
        try expectState(notes: "later", flags: ["B"], domains: ["b.example.com"])
    }

    @Test func undoingTheRestoreBringsTheImportedStateBack() throws {
        defer { cleanUp() }
        try setState(notes: "original", flags: ["A"], domains: ["a.example.com"])
        let checkpoint = try snapshots.takeNext(kind: .manual, label: "Before import", includesSettings: true)
        try setState(notes: "imported", flags: ["B"], domains: ["b.example.com"])
        let result = try snapshots.restore(id: checkpoint)
        _ = try snapshots.restore(id: try #require(result.beforeRestoreID))
        try expectState(notes: "imported", flags: ["B"], domains: ["b.example.com"])
    }

    @Test func diffCountCountsNotesAndSettings() throws {
        defer { cleanUp() }
        try setState(notes: "original", flags: ["A"], domains: [])
        let checkpoint = try snapshots.takeNext(kind: .manual, label: "Before import", includesSettings: true)
        #expect(try snapshots.diffCount(id: checkpoint) == 0)
        try setState(notes: "imported", flags: ["B"], domains: [])
        #expect(try snapshots.diffCount(id: checkpoint) == 2)
    }
}
