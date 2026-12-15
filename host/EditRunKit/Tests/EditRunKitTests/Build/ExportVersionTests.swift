import Testing
import Foundation
@testable import EditRunKit

@Suite struct ExportVersionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExportVersionTests-\(UUID().uuidString)")
    private var store: ProjectStore { ProjectStore(root: root) }

    private func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    @Test func formatsBuildNumberDotSequence() {
        #expect(ExportVersion.bundleVersion(buildNumber: 42, exportSequence: 3) == "42.3")
    }

    @Test func twoExportsOfTheSameBuildAreOrdered() throws {
        let project = try store.create(name: "Timer")
        let first = ExportVersion.bundleVersion(buildNumber: 42, exportSequence: try store.nextExportSequence(project.id))
        let second = ExportVersion.bundleVersion(buildNumber: 42, exportSequence: try store.nextExportSequence(project.id))
        #expect(isNewer(second, than: first))
    }

    @Test func aNewBuildIsNewerEvenWithTheSequenceRestarted() {
        #expect(isNewer(ExportVersion.bundleVersion(buildNumber: 43, exportSequence: 1),
                        than: ExportVersion.bundleVersion(buildNumber: 42, exportSequence: 12)))
    }

    @Test func tenthExportOutranksNinth() {
        #expect(isNewer(ExportVersion.bundleVersion(buildNumber: 5, exportSequence: 10),
                        than: ExportVersion.bundleVersion(buildNumber: 5, exportSequence: 9)))
    }

    @Test func theSequenceSurvivesAReloadOfTheStore() throws {
        let project = try store.create(name: "Timer")
        #expect(try store.nextExportSequence(project.id) == 1)
        #expect(try store.nextExportSequence(project.id) == 2)
        #expect(try store.nextExportSequence(project.id) == 3)
    }

    @Test func sequencesAreIndependentPerProjectAndGoWhenTheProjectIsDeleted() throws {
        let a = try store.create(name: "Alpha")
        let b = try store.create(name: "Beta")
        _ = try store.nextExportSequence(a.id); _ = try store.nextExportSequence(a.id)
        #expect(try store.nextExportSequence(b.id) == 1)
        try store.delete(a.id)
        #expect(!FileManager.default.fileExists(atPath: store.directory(a.id).path))
    }

    @Test func aCorruptSequenceFileRestartsRatherThanFailing() throws {
        let project = try store.create(name: "Timer")
        try Data("not json".utf8).write(to: store.directory(project.id).appendingPathComponent(ProjectStore.exportSequenceName))
        #expect(try store.nextExportSequence(project.id) == 1)
    }
}
