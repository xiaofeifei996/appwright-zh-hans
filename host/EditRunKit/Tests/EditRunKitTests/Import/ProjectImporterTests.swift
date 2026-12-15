import Testing
import Foundation
@testable import EditRunKit

/// A temp folder holding `Projects/` (the store root) and, beside it, the importer's staging folder.
struct ImportFixture {
    let base: URL
    let store: ProjectStore
    var importer: ProjectImporter { ProjectImporter(store: store) }
    var stagingRoot: URL { base.appendingPathComponent(ProjectImporter.stagingFolderName) }

    init(suite: String) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)-\(UUID().uuidString)")
        store = ProjectStore(root: base.appendingPathComponent("Projects"))
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }

    func stagingContents() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)) ?? [] }

    static let bundleID = "studio.blackpaw.guest.pdeadbeef"

    static func shareSourceTree(bundleID: String? = ImportFixture.bundleID, name: String = "Weather",
                                assetOrder: [String] = ["data.json"]) -> ImportTree {
        var manifest = SharedProjectManifest(project: Project(
            id: UUID(), name: name, displayName: name, bundleID: bundleID ?? "", fileOrder: ["App.swift", "View.swift"],
            assetOrder: assetOrder, allowedDomains: ["api.example.com"], template: .list))
        manifest.bundleID = bundleID
        return .memory([
            "\(name)/project.json": Data(TreeFixture.manifestJSON(manifest).utf8),
            "\(name)/App.swift": Data("@main struct A {}".utf8),
            "\(name)/View.swift": Data("struct V {}".utf8),
            "\(name)/Assets/data.json": Data("{}".utf8),
            "\(name)/Assets/Sounds/click.json": Data("[]".utf8),
            "\(name)/Packages.resolved": Data(#"{"version":1,"requirements":[],"pins":[]}"#.utf8),
            "\(name)/notes.md": Data("remember".utf8),
        ])
    }

    func mapping(_ tree: ImportTree) throws -> ImportMapping {
        try ImportMapper.map(tree, context: ImportContext(fallbackName: "zip")).get()
    }
}

@Suite struct ProjectImporterTests {
    @Test func aNewImportCreatesTheProjectAndKeepsTheBundleID() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = ImportFixture.shareSourceTree()
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .created(let project) = try fx.importer.commitNew(staged) else { Issue.record("expected created"); return }
        #expect(project.bundleID == ImportFixture.bundleID)
        #expect(fx.store.list().projects.map(\.id) == [project.id])
        let loaded = try fx.store.load(project.id)
        #expect(loaded.fileOrder == ["App.swift", "View.swift"] && loaded.allowedDomains == ["api.example.com"])
        #expect(loaded.template == .list)
        #expect(try fx.store.read(file: "App.swift", in: project.id) == "@main struct A {}")
        #expect(Set(fx.store.assetStore(for: project.id).list().map(\.name)) == ["data.json", "Sounds/click.json"])
        #expect(ProjectNotes(projectDir: fx.store.directory(project.id)).read() == "remember")
        #expect(FileManager.default.fileExists(atPath: fx.store.directory(project.id).appendingPathComponent("Packages.resolved").path))
        #expect(fx.stagingContents().isEmpty)
        #expect(staged.report.isClean)
    }

    @Test func aCollidingBundleIDIsDetectedAndNothingIsCreated() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = ImportFixture.shareSourceTree()
        let first = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .created(let existing) = try fx.importer.commitNew(first) else { Issue.record("expected created"); return }
        let second = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .collision(let found) = try fx.importer.commitNew(second) else { Issue.record("expected a collision"); return }
        #expect(found.id == existing.id)
        #expect(fx.store.list().projects.count == 1)
        #expect(fx.stagingContents() == [second.directory.lastPathComponent])
    }

    @Test func anInvalidBundleIDGetsAFreshOneAndAWarning() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = ImportFixture.shareSourceTree(bundleID: "com.evil.app")
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .created(let project) = try fx.importer.commitNew(staged) else { Issue.record("expected created"); return }
        #expect(OrphanSweep.isProjectBundleID(project.bundleID) && project.bundleID != "com.evil.app")
        #expect(staged.report.warnings.contains(.bundleIDReplaced))
    }

    @Test func aBestEffortImportGetsAFreshBundleIDAndNoWarning() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = TreeFixture.tree(["Sources/App.swift": "@main struct A {}"])
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .created(let project) = try fx.importer.commitNew(staged) else { Issue.record("expected created"); return }
        #expect(OrphanSweep.isProjectBundleID(project.bundleID))
        #expect(!staged.report.warnings.contains(.bundleIDReplaced))
        #expect(try fx.store.load(project.id).template == .blank)
    }

    @Test func aFailureWhileStagingLeavesNothingBehind() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let good = ImportFixture.shareSourceTree()
        let broken = ImportTree(files: good.files) { path in
            if path.hasSuffix("View.swift") { throw CocoaError(.fileReadUnknown) }
            return try good.read(path)
        }
        #expect(throws: ImportError.unreadable("Weather/View.swift")) { try fx.importer.stage(try fx.mapping(good), from: broken) }
        #expect(fx.store.list().projects.isEmpty)
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func discardRemovesTheStagingFolder() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = ImportFixture.shareSourceTree()
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        #expect(fx.stagingContents().count == 1)
        fx.importer.discard(staged)
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func staleStagingFoldersArePurgedWhenAnImporterIsMade() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let stale = fx.stagingRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let past = Date().addingTimeInterval(-2 * ProjectImporter.stagingMaxAge)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: stale.path)
        let fresh = fx.stagingRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        _ = ProjectImporter(store: fx.store)
        #expect(fx.stagingContents() == [fresh.lastPathComponent])
    }

    @Test func stagingNeverOverwritesAFileThatFoldsToTheSameName() throws {
        let fx = try ImportFixture(suite: "ProjectImporterTests")
        defer { fx.cleanUp() }
        let tree = TreeFixture.tree(["a.swift": "@main struct A {}", "b.swift": "struct B {}"])
        let mapped = try fx.mapping(tree)
        var plan = mapped.plan
        plan.sources = [.init(name: "\u{3C3}.swift", path: "a.swift"), .init(name: "\u{3C2}.swift", path: "b.swift")]
        #expect(throws: ImportError.self) { try fx.importer.stage(ImportMapping(plan: plan, report: mapped.report), from: tree) }
        #expect(fx.stagingContents().isEmpty)
    }
}
