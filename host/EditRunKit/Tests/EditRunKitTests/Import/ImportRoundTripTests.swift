import Testing
import Foundation
@testable import EditRunKit

@Suite struct ImportRoundTripTests {
    /// Every file under a project folder by relative path, except the manifest (compared as a `Project`).
    private func files(in dir: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = try #require(FileManager.default.enumerator(atPath: dir.path))
        while let path = enumerator.nextObject() as? String {
            guard path != ProjectStore.manifestName else { continue }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(path).path, isDirectory: &isDirectory)
            if !isDirectory.boolValue { result[path] = try Data(contentsOf: dir.appendingPathComponent(path)) }
        }
        return result
    }

    /// The project's JSON without `id`.
    private func fields(_ project: Project) throws -> NSDictionary {
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        return object.filter { $0.key != "id" } as NSDictionary
    }

    @Test func anExportImportsBackFieldForField() throws {
        let exporting = try ImportFixture(suite: "ImportRoundTripTests")
        let importing = try ImportFixture(suite: "ImportRoundTripTests")
        defer { exporting.cleanUp(); importing.cleanUp() }

        let store = exporting.store
        var project = try store.create(name: "Weather Card", template: .list)
        let id = project.id
        project = try store.setIcon(id, AppIcon(symbol: "sun.max", tint: .orange))
        var build = BuildSettings(swiftMode: .six, strictConcurrency: .targeted, optimization: .release, customFlags: ["BETA"])
        build.customFlags.append("DEMO")
        try store.setBuildSettings(id, build)
        try store.setAllowedDomains(id, ["api.example.com", "komga.local:25600"])
        try store.setOrigin(id, ProjectOrigin(repo: "o/r", ref: "feature/x", sha: String(repeating: "c", count: 40), subdir: "App"))
        project = try store.load(id)
        _ = try store.reorderFiles(projectID: id, order: project.fileOrder.reversed())
        let assets = store.assetStore(for: id)
        try assets.write(name: "data.json", data: Data("{\"a\":1}".utf8))
        try assets.write(name: "Sounds/click.caf", data: Data("caff-bytes".utf8))
        try assets.write(name: "fr.lproj/Localizable.strings", data: Data("\"a\" = \"b\";".utf8))
        try Data(#"{"version":1,"requirements":[],"pins":[]}"#.utf8).write(to: store.directory(id).appendingPathComponent("Packages.resolved"))
        try ProjectNotes(projectDir: store.directory(id)).write("Keep the forecast card compact.")
        try Data("chat".utf8).write(to: store.directory(id).appendingPathComponent("agent/thread.json"))
        let original = try store.load(id)

        let zip = exporting.base.appendingPathComponent("export.zip")
        try SourceArchive.write(project: original, dir: store.directory(id), to: zip)
        let extracted = importing.base.appendingPathComponent("extracted")
        try ProjectZipExtractor.extract(zip: zip, to: extracted)
        let tree = try ImportTree.scan(directory: extracted)
        let mapping = try ImportMapper.map(tree, context: ImportContext(fallbackName: "export")).get()
        #expect(mapping.report.isClean)
        let staged = try importing.importer.stage(mapping, from: tree)
        guard case .created(let imported) = try importing.importer.commitNew(staged) else { Issue.record("expected created"); return }

        let reloaded = try importing.store.load(imported.id)
        #expect(try fields(reloaded) == fields(original))
        var expected = try files(in: store.directory(id))
        expected["agent/thread.json"] = nil  // chats are not exported
        #expect(try files(in: importing.store.directory(imported.id)) == expected)
    }
}
