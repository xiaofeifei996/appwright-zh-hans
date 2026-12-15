import Foundation

public struct ImportReplaceResult: Equatable, Sendable {
    public let project: Project
    /// The "Before import" checkpoint; restoring it undoes the replace.
    public let checkpointID: Int
}

public enum ImportReplaceError: Error, Equatable, LocalizedError {
    /// A step of the replace failed. When the automatic rollback failed too, the "Before import" checkpoint
    /// `checkpointID` still holds the project as it was.
    case replaceFailed(underlying: String, rollbackFailed: Bool, checkpointID: Int)

    public var errorDescription: String? {
        switch self {
        case let .replaceFailed(underlying, false, _):
            "The import failed, and the project was put back as it was: \(underlying)"
        case let .replaceFailed(underlying, true, _):
            "The import failed (\(underlying)) and the project couldn't be put back automatically. "
                + "Restore the checkpoint “\(ProjectImporter.replaceCheckpointLabel)” to undo it."
        }
    }
}

/// The parts of a replace, in order; tests use them to inject a failure.
enum ImportReplaceStep: Equatable, Sendable { case sources, assets, packages, notes, settings }

extension ProjectImporter {
    static let replaceCheckpointLabel = "Before import"

    /// Swaps the staged content into an existing project: sources, assets, `Packages.resolved`, notes, `build`,
    /// `allowedDomains`, `origin` and the asset order. The project keeps its id, bundle ID, name, display name, icon, chats and
    /// checkpoints. A checkpoint covering all of it is taken first; any later failure restores it and rethrows.
    /// The staging folder is removed either way.
    public func commitReplace(_ staged: StagedImport, into id: UUID) throws -> ImportReplaceResult {
        defer { discard(staged) }
        let sources = try stagedSources(staged)
        let snapshots = AgentSnapshotStore(store: store, projectID: id)
        let checkpoint = try snapshots.takeNext(kind: .manual, label: Self.replaceCheckpointLabel, includesSettings: true)
        do {
            try replaceContent(of: id, with: staged, sources: sources)
        } catch {
            var rollbackFailed = false
            do { try snapshots.rollBack(to: checkpoint) } catch { rollbackFailed = true }
            throw ImportReplaceError.replaceFailed(underlying: error.localizedDescription, rollbackFailed: rollbackFailed,
                                                   checkpointID: checkpoint)
        }
        return ImportReplaceResult(project: try store.load(id), checkpointID: checkpoint)
    }

    /// The staged sources as text, read before anything changes; a file that isn't UTF-8 fails the replace.
    private func stagedSources(_ staged: StagedImport) throws(ImportError) -> [(name: String, contents: String)] {
        try staged.project.fileOrder.map { name throws(ImportError) in
            guard let data = try? Data(contentsOf: staged.directory.appendingPathComponent(name)),
                  let text = String(data: data, encoding: .utf8) else { throw .unreadable(name) }
            return (name: name, contents: text)
        }
    }

    private func replaceContent(of id: UUID, with staged: StagedImport, sources: [(name: String, contents: String)]) throws {
        let source = staged.directory
        let target = store.directory(id)

        try replaceStepHook(.sources)
        try store.replaceSources(of: id, with: sources)

        try replaceStepHook(.assets)
        try swapAssets(from: source.appendingPathComponent(ProjectAssetStore.folderName), into: store.assetStore(for: id).directory)

        try replaceStepHook(.packages)
        try replaceFile(source.appendingPathComponent(PackagesResolved.fileName), at: target.appendingPathComponent(PackagesResolved.fileName))

        try replaceStepHook(.notes)
        let notes = "agent/" + ProjectNotes.fileName
        try replaceFile(source.appendingPathComponent(notes), at: target.appendingPathComponent(notes))

        try replaceStepHook(.settings)
        try store.setBuildSettings(id, staged.project.build)
        try store.setAllowedDomains(id, staged.project.allowedDomains)
        try store.setOrigin(id, staged.project.origin)
        try store.setAssetOrder(id, staged.project.assetOrder)
    }

    /// Moves the old folder aside, the new one in, then deletes the old one; a failed move puts the old one back.
    private func swapAssets(from incoming: URL, into assets: URL) throws {
        let fm = FileManager.default
        let aside = assets.deletingLastPathComponent().appendingPathComponent("Assets.replaced-\(UUID().uuidString)")
        let hadAssets = fm.fileExists(atPath: assets.path)
        if hadAssets { try fm.moveItem(at: assets, to: aside) }
        do {
            if fm.fileExists(atPath: incoming.path) { try fm.moveItem(at: incoming, to: assets) }
        } catch {
            if hadAssets { try? fm.moveItem(at: aside, to: assets) }
            throw error
        }
        if hadAssets { try? fm.removeItem(at: aside) }
    }

    /// Makes `target` a copy of `source`, or removes it when there is no source.
    private func replaceFile(_ source: URL, at target: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: source.path) {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: source).write(to: target, options: .atomic)
        } else if fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
    }
}
