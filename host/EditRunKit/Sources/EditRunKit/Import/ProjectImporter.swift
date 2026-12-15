import Foundation

/// An import written to a staging folder, not yet a project.
public struct StagedImport: Sendable {
    public let directory: URL
    /// The manifest the project gets on commit: a fresh id, and the archive's bundle ID when it is usable.
    public let project: Project
    public let plan: ImportPlan
    public let report: ImportReport
}

public enum ImportCommitOutcome: Equatable, Sendable {
    case created(Project)
    /// A local project already has the staged bundle ID; nothing was created. Replace it or import a copy.
    case collision(existing: Project)
}

/// Writes an import plan to a staging folder beside the projects folder (so `list()` never sees a half-written
/// project, and the commit is a rename on the same volume), then commits it as a new project.
public struct ProjectImporter {
    public static let stagingFolderName = "ProjectImports"
    /// Staging folders older than this are leftovers of a crash or a cancel and are purged.
    public static let stagingMaxAge: TimeInterval = 60 * 60

    let store: ProjectStore
    /// Runs before each step of a replace; a test seam for failures mid-replace.
    var replaceStepHook: (ImportReplaceStep) throws -> Void = { _ in }
    private let makeUUID: () -> UUID
    private let now: () -> Date

    public init(store: ProjectStore, makeUUID: @escaping () -> UUID = UUID.init, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.makeUUID = makeUUID
        self.now = now
        purgeStaleStaging()
    }

    public var stagingRoot: URL {
        store.root.deletingLastPathComponent().appendingPathComponent(Self.stagingFolderName)
    }

    // MARK: Staging

    public func stage(_ mapping: ImportMapping, from tree: ImportTree) throws(ImportError) -> StagedImport {
        let plan = mapping.plan
        var report = mapping.report
        let id = makeUUID()
        let bundleID: String
        if let kept = plan.bundleID, OrphanSweep.isProjectBundleID(kept) {
            bundleID = kept
        } else {
            if plan.bundleID != nil { report.warnings.append(.bundleIDReplaced) }
            bundleID = ProjectStore.bundleID(for: id)
        }
        let project = Project(id: id, name: plan.name, displayName: plan.displayName, bundleID: bundleID,
                              fileOrder: plan.sources.map(\.name), icon: plan.icon, assetOrder: plan.assetOrder,
                              allowedDomains: plan.allowedDomains, template: plan.template, build: plan.build,
                              origin: plan.origin)
        let directory = stagingRoot.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try write(plan, from: tree, into: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw (error as? ImportError) ?? .writeFailed(error.localizedDescription)
        }
        return StagedImport(directory: directory, project: project, plan: plan, report: report)
    }

    private func write(_ plan: ImportPlan, from tree: ImportTree, into directory: URL) throws {
        for source in plan.sources {
            try copy(source.path, from: tree, to: try Self.url(source.name, under: directory, allowsFolders: false))
        }
        let assets = directory.appendingPathComponent(ProjectAssetStore.folderName)
        for asset in plan.assets {
            try copy(asset.path, from: tree, to: try Self.url(asset.name, under: assets, allowsFolders: true))
        }
        if let path = plan.packagesResolved {
            try copy(path, from: tree, to: directory.appendingPathComponent(PackagesResolved.fileName))
        }
        if let path = plan.notes {
            try copy(path, from: tree, to: directory.appendingPathComponent("agent").appendingPathComponent(ProjectNotes.fileName))
        }
    }

    private func copy(_ path: String, from tree: ImportTree, to url: URL) throws {
        let data: Data
        do { data = try tree.read(path) } catch { throw ImportError.unreadable(path) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Never replace a file already staged: two names that one file system treats as the same must not merge.
        try data.write(to: url, options: .withoutOverwriting)
    }

    /// `name` under `root`, refusing any component that could leave it. The mapper already validated every name;
    /// this is the last check before a write.
    static func url(_ name: String, under root: URL, allowsFolders: Bool) throws(ImportError) -> URL {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, allowsFolders || parts.count == 1,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") && !$0.contains("\\") }) else {
            throw .writeFailed("“\(name)” isn't a safe name")
        }
        return parts.reduce(root) { $0.appendingPathComponent($1) }
    }

    // MARK: Commit

    /// Creates the project, unless a local one has the staged bundle ID: then nothing changes and the staging stays
    /// for `commitReplace`, `commitCopy` or `discard`.
    public func commitNew(_ staged: StagedImport) throws(ImportError) -> ImportCommitOutcome {
        if let existing = store.project(withBundleID: staged.project.bundleID) { return .collision(existing: existing) }
        return .created(try adopt(staged, as: staged.project))
    }

    /// Creates the project with a fresh bundle ID. The colliding project is untouched.
    public func commitCopy(_ staged: StagedImport) throws(ImportError) -> Project {
        let p = staged.project
        let copy = Project(id: p.id, name: p.name, displayName: p.displayName, bundleID: ProjectStore.bundleID(for: p.id),
                           fileOrder: p.fileOrder, icon: p.icon, assetOrder: p.assetOrder, allowedDomains: p.allowedDomains,
                           template: p.template, build: p.build, origin: p.origin)
        return try adopt(staged, as: copy)
    }

    private func adopt(_ staged: StagedImport, as project: Project) throws(ImportError) -> Project {
        do {
            return try store.adoptStaged(at: staged.directory, project: project)
        } catch {
            discard(staged)
            throw .writeFailed(error.localizedDescription)
        }
    }

    public func discard(_ staged: StagedImport) {
        try? FileManager.default.removeItem(at: staged.directory)
    }

    private func purgeStaleStaging() {
        let fm = FileManager.default
        let cutoff = now().addingTimeInterval(-Self.stagingMaxAge)
        for name in (try? fm.contentsOfDirectory(atPath: stagingRoot.path)) ?? [] {
            let url = stagingRoot.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }
}
