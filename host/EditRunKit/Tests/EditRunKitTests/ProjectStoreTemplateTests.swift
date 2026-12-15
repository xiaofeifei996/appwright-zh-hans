import Testing
import Foundation
@testable import EditRunKit

private func makeStore() -> ProjectStore {
    ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("StoreTemplate-\(UUID().uuidString)"))
}

@Suite struct ProjectStoreTemplateTests {
    @Test func createWritesTheTemplatesFilesInOrderAndRemembersTheTemplate() throws {
        let store = makeStore()
        let project = try store.create(name: "Egg Timer", template: .timer)
        #expect(project.fileOrder == ProjectTemplate.timer.files.map(\.name))
        #expect(project.template == .timer)
        for file in ProjectTemplate.timer.files {
            #expect(try store.read(file: file.name, in: project.id) == file.contents)
        }
        #expect(try store.load(project.id).template == .timer)
    }

    @Test func createDefaultsToBlank() throws {
        let store = makeStore()
        let project = try store.create(name: "Plain")
        #expect(project.template == .blank)
        #expect(project.fileOrder == ["App.swift", "ContentView.swift"])
    }

    @Test func aManifestWithoutATemplateKeyStillDecodesAsNil() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"Old","displayName":"Old","bundleID":"studio.blackpaw.guest.pabc","fileOrder":["App.swift"]}
        """
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.template == nil)
    }

    @Test func theTemplateRoundTripsThroughTheManifest() throws {
        let project = Project(id: UUID(), name: "G", displayName: "G", bundleID: "b", fileOrder: ["App.swift"], template: .game)
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.template == .game)
    }
}
