import Testing
import Foundation
@testable import EditRunKit

private func makeStore() throws -> (ProjectStore, Project, ProjectNotes) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("NotesTests-\(UUID().uuidString)"))
    let project = try store.create(name: "N")
    return (store, project, ProjectNotes(projectDir: store.directory(project.id)))
}

@Suite struct ProjectNotesTests {
    @Test func roundTripsThroughAgentNotesMd() throws {
        let (store, project, notes) = try makeStore()
        try notes.write("A tide-table app.\nDecision: SwiftData.")
        #expect(notes.read() == "A tide-table app.\nDecision: SwiftData.")
        let url = store.directory(project.id).appendingPathComponent("agent/notes.md")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func readIsNilWhenThereAreNoNotes() throws {
        let (_, _, notes) = try makeStore()
        #expect(notes.read() == nil)
    }

    @Test func theCapCountsUTF8BytesNotCharacters() throws {
        let (_, _, notes) = try makeStore()
        // "é" is 2 bytes: 2048 of them is exactly 4096 bytes but only 2048 characters.
        let exact = String(repeating: "é", count: 2048)
        try notes.write(exact)
        #expect(notes.read() == exact)
        let over = exact + "a"
        #expect(throws: ProjectNotes.Error.tooLarge(bytes: 4097)) { try notes.write(over) }
        #expect(notes.read() == exact, "a rejected write leaves the old notes")
    }

    @Test func theTooLargeMessageNamesTheCap() {
        #expect(ProjectNotes.Error.tooLarge(bytes: 5000).localizedDescription.contains("4096"))
    }

    @Test func clearingRemovesTheFile() throws {
        let (store, project, notes) = try makeStore()
        try notes.write("something")
        try notes.clear()
        #expect(notes.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.directory(project.id).appendingPathComponent("agent/notes.md").path))
        try notes.clear()  // clearing nothing is not an error
    }

    @Test func emptyOrWhitespaceContentsCountAsAClear() throws {
        let (_, _, notes) = try makeStore()
        try notes.write("something")
        try notes.write("  \n\t ")
        #expect(notes.read() == nil)
    }

    @Test func theBuildNeverSeesTheFile() throws {
        let (store, project, notes) = try makeStore()
        let before = try store.load(project.id)
        try notes.write("secret-free notes")
        let after = try store.load(project.id)
        #expect(after.fileOrder == before.fileOrder)
        #expect(after.assetOrder == before.assetOrder)
        #expect(store.assetStore(for: project.id).list().isEmpty)
    }
}
