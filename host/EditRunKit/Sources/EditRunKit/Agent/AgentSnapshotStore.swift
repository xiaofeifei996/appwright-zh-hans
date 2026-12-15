import Foundation

public enum AgentSnapshotError: Error, Equatable, Sendable {
    case nothingToUndo
    case corrupt(String)
    case notFound(Int)
    /// Only manual checkpoints are deleted by hand; the others age out.
    case notDeletable(Int)
    /// Undo would restore an agent checkpoint taken before an import replaced the project, mixing the two; restoring
    /// the "Before import" checkpoint is the way back.
    case undoCrossesImport(beforeImportID: Int)
}

/// A project's checkpoints. Agent ones belong to a chat and live with it, under `agent/snapshots/<n>/`: a new chat or an
/// opened old one swaps them. Manual and before-restore ones belong to the project, under `agent/checkpoints/<n>/`, which
/// no chat operation touches. A checkpoint's id is its folder number for an agent one and `-(number + 1)` for a project
/// one, so ids are unique across both and the sign says which store holds it. Each holds every `fileOrder` source plus `order.json`, a
/// `meta.json` (date, kind, label), a clone of `Assets/` and `Packages.resolved`. The project's own `.swift` listing never
/// sees them. A directory without `meta.json` predates checkpoints: it counts as an agent checkpoint, holds sources only,
/// and restoring it leaves assets and packages as they are.
public struct AgentSnapshotStore {
    static let orderFileName = "order.json"
    static let metaFileName = "meta.json"
    /// Present only in a checkpoint that covers settings: the project's `build`, `allowedDomains`, `origin` and `assetOrder`. Such a checkpoint
    /// also holds the agent notes when there were any, and restoring it removes notes written since.
    static let settingsFileName = "settings.json"

    struct Settings: Codable, Equatable {
        let build: BuildSettings
        let allowedDomains: [String]
        let origin: ProjectOrigin?
        /// Nil in checkpoints written before it was kept.
        let assetOrder: [String]?
    }
    static let tempPrefix = ".tmp-"
    /// Agent checkpoints kept, and manual plus before-restore ones kept (one shared cap).
    public static let agentKept = 30
    public static let otherKept = 20

    private let store: ProjectStore
    private let projectID: UUID
    private let now: () -> Date

    public init(store: ProjectStore, projectID: UUID, now: @escaping () -> Date = Date.init) {
        self.store = store; self.projectID = projectID; self.now = now
    }

    /// The chat's agent checkpoints.
    private var root: URL { store.directory(projectID).appendingPathComponent("agent/snapshots") }
    /// The project's manual and before-restore checkpoints, kept across chats.
    private var projectRoot: URL { store.directory(projectID).appendingPathComponent("agent/checkpoints") }
    private static func isProjectLevel(_ id: Int) -> Bool { id < 0 }
    private static func projectID(number: Int) -> Int { -(number + 1) }
    private func root(for id: Int) -> URL { Self.isProjectLevel(id) ? projectRoot : root }
    private func folderName(_ id: Int) -> String { String(Self.isProjectLevel(id) ? -(id + 1) : id) }
    private func directory(_ id: Int) -> URL { root(for: id).appendingPathComponent(folderName(id)) }
    private var projectDirectory: URL { store.directory(projectID) }
    private var assetsDirectory: URL { store.assetStore(for: projectID).directory }
    private var packagesFile: URL { projectDirectory.appendingPathComponent(PackagesResolved.fileName) }
    private var notesFile: URL { projectDirectory.appendingPathComponent("agent").appendingPathComponent(ProjectNotes.fileName) }

    // MARK: Listing

    /// The chat's agent checkpoint numbers on disk, ascending. Project-level ones are not the chat's: they never make a
    /// chat non-empty. Temp directories and anything non-numeric are ignored.
    public func available() -> [Int] { Self.numbers(in: root) }

    private static func numbers(in directory: URL) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { Int($0) }.filter { $0 >= 0 }.sorted()
    }

    /// The chat's newest agent checkpoint number.
    public func latest() -> Int? { available().last }

    /// The newest agent checkpoint: what Undo restores.
    public func latestAgent() -> Int? { latest() }

    /// Every checkpoint the project has: the chat's agent ones and all project-level ones, newest first.
    public func list() -> [Checkpoint] {
        let project = Self.numbers(in: projectRoot).reversed().map { Self.projectID(number: $0) }
        let agent = available().reversed()
        let all = (project + agent).enumerated().map { (order: $0.offset, checkpoint: Checkpoint(id: $0.element, meta: meta(of: $0.element))) }
        return all.sorted { lhs, rhs in
            lhs.checkpoint.meta.date != rhs.checkpoint.meta.date ? lhs.checkpoint.meta.date > rhs.checkpoint.meta.date : lhs.order < rhs.order
        }.map(\.checkpoint)
    }

    private func exists(_ id: Int) -> Bool { FileManager.default.fileExists(atPath: directory(id).path) }

    private func meta(of n: Int) -> CheckpointMeta {  // `n` is an id
        let dir = directory(n)
        if let data = try? Data(contentsOf: dir.appendingPathComponent(Self.metaFileName)),
           let meta = try? Self.decoder.decode(CheckpointMeta.self, from: data) { return meta }
        let modified = (try? FileManager.default.attributesOfItem(atPath: dir.path))?[.modificationDate] as? Date
        return CheckpointMeta(date: modified ?? .distantPast, kind: .agent, label: "")
    }

    private func hasMeta(_ n: Int) -> Bool {
        FileManager.default.fileExists(atPath: directory(n).appendingPathComponent(Self.metaFileName).path)
    }

    private static var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    // MARK: Taking

    /// Writes to a temp directory and renames it into place, so a crash never leaves half a checkpoint. Refuses a project
    /// whose `Assets/` holds a symbolic link or anything but plain files and folders.
    ///
    /// `n` is the chat's checkpoint number for an agent checkpoint and a project-level folder number for the others;
    /// either way the result is addressed by `id` (see the type's note). `includesSettings` also keeps the agent notes,
    /// `build` and `allowedDomains`, for a checkpoint taken before something replaces them (an import).
    @discardableResult
    public func take(n: Int, kind: CheckpointKind = .agent, label: String = "", includesSettings: Bool = false) throws -> Int {
        let fm = FileManager.default
        let id = kind == .agent ? n : Self.projectID(number: n)
        let root = root(for: id)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        removeTempDirectories()
        let project = try store.load(projectID)
        let temp = root.appendingPathComponent("\(Self.tempPrefix)\(n)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        do {
            for name in project.fileOrder {
                try Data(store.read(file: name, in: projectID).utf8).write(to: temp.appendingPathComponent(name))
            }
            try JSONEncoder().encode(project.fileOrder).write(to: temp.appendingPathComponent(Self.orderFileName))
            try cloneAssets(to: temp.appendingPathComponent(ProjectAssetStore.folderName))
            if fm.fileExists(atPath: packagesFile.path) {
                try Self.clone(packagesFile, to: temp.appendingPathComponent(PackagesResolved.fileName))
            }
            if includesSettings {
                let settings = Settings(build: project.build, allowedDomains: project.allowedDomains, origin: project.origin, assetOrder: project.assetOrder)
                try JSONEncoder().encode(settings).write(to: temp.appendingPathComponent(Self.settingsFileName))
                if fm.fileExists(atPath: notesFile.path) {
                    try Self.clone(notesFile, to: temp.appendingPathComponent(ProjectNotes.fileName))
                }
            }
            let meta = CheckpointMeta(date: now(), kind: kind, label: Checkpoint.clean(label))
            try Self.encoder.encode(meta).write(to: temp.appendingPathComponent(Self.metaFileName))
            try? fm.removeItem(at: directory(id))
            try fm.moveItem(at: temp, to: directory(id))
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        return id
    }

    /// Takes a checkpoint under the next free number of its store and returns its id.
    @discardableResult
    public func takeNext(kind: CheckpointKind, label: String, includesSettings: Bool = false) throws -> Int {
        let numbers = kind == .agent ? available() : Self.numbers(in: projectRoot)
        let (next, overflow) = (numbers.last ?? -1).addingReportingOverflow(1)
        guard !overflow else { throw AgentSnapshotError.corrupt("checkpoint numbering can't advance") }
        return try take(n: next, kind: kind, label: label, includesSettings: includesSettings)
    }

    // MARK: End state

    /// The sources of a checkpoint: file order and text.
    public struct Sources: Equatable, Sendable {
        public let order: [String]
        public let files: [String: String]
    }

    static let endFolderName = ".end"

    /// Saves the project's sources as they are now, next to checkpoint `id`'s own, as the state the request that took it
    /// left behind. Sources only, no assets. A second call replaces the first. It lives in the checkpoint's folder, so
    /// undo and pruning remove it with the start; restoring and `diffCount` never read it.
    public func recordEnd(id: Int) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory(id).path) else { throw AgentSnapshotError.notFound(id) }
        let project = try store.load(projectID)
        let temp = directory(id).appendingPathComponent("\(Self.tempPrefix)end")
        try? fm.removeItem(at: temp)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        do {
            for name in project.fileOrder { try Data(store.read(file: name, in: projectID).utf8).write(to: temp.appendingPathComponent(name)) }
            try JSONEncoder().encode(project.fileOrder).write(to: temp.appendingPathComponent(Self.orderFileName))
            let end = directory(id).appendingPathComponent(Self.endFolderName)
            try? fm.removeItem(at: end)
            try fm.moveItem(at: temp, to: end)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// The project's sources when checkpoint `id` was taken; nil when it is gone.
    public func sources(id: Int) throws -> Sources? { try readSources(in: directory(id)) }

    /// Whether checkpoint `id` has an end state saved; a file check, cheap enough for a view to ask.
    public func hasEnd(id: Int) -> Bool {
        FileManager.default.fileExists(atPath: directory(id).appendingPathComponent(Self.endFolderName).appendingPathComponent(Self.orderFileName).path)
    }

    /// The project's sources when the request that took checkpoint `id` finished; nil when none were recorded.
    public func endSources(id: Int) throws -> Sources? { try readSources(in: directory(id).appendingPathComponent(Self.endFolderName)) }

    private func readSources(in dir: URL) throws -> Sources? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(Self.orderFileName)) else { return nil }
        let order: [String]
        do { order = try JSONDecoder().decode([String].self, from: data) } catch { throw AgentSnapshotError.corrupt("order.json: \(error.localizedDescription)") }
        var files: [String: String] = [:]
        for name in order {
            try ProjectStore.validateFileName(name, existing: Array(files.keys))
            files[name] = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        }
        return Sources(order: order, files: files)
    }

    // MARK: Restoring

    /// Undo: restores the newest agent checkpoint, then removes it. No before-restore checkpoint is taken.
    @discardableResult
    public func restoreLatest() throws -> [String] {
        guard let n = latestAgent() else { throw AgentSnapshotError.nothingToUndo }
        if let barrier = newestSettingsCheckpoint(), meta(of: n).date < barrier.date {
            throw AgentSnapshotError.undoCrossesImport(beforeImportID: barrier.id)
        }
        let prepared = try prepare(n)
        try apply(prepared)
        try FileManager.default.removeItem(at: directory(n))
        return prepared.order
    }

    /// The newest project-level checkpoint that covers settings (taken before an import replaced the project).
    private func newestSettingsCheckpoint() -> (id: Int, date: Date)? {
        Self.numbers(in: projectRoot).map { Self.projectID(number: $0) }
            .filter { FileManager.default.fileExists(atPath: directory($0).appendingPathComponent(Self.settingsFileName).path) }
            .map { (id: $0, date: meta(of: $0).date) }
            .max { $0.date < $1.date }
    }

    /// Restores checkpoint `id` and removes it, taking no before-restore checkpoint: the rollback of a failed import,
    /// which must not need disk space for another copy.
    func rollBack(to id: Int) throws {
        guard exists(id) else { throw AgentSnapshotError.notFound(id) }
        try apply(try prepare(id))
        try FileManager.default.removeItem(at: directory(id))
    }

    /// Restores any checkpoint and keeps it. A before-restore checkpoint is taken first, so the restore can be undone;
    /// the checkpoint is read and validated before anything is touched.
    public func restore(id: Int) throws -> RestoreResult {
        guard exists(id) else { throw AgentSnapshotError.notFound(id) }
        let prepared = try prepare(id)
        let before = try takeNext(kind: .beforeRestore, label: "Before restoring '\(prepared.title)'",
                                  includesSettings: prepared.settings != nil)
        try apply(prepared)
        try prune(protecting: [id, before])
        return RestoreResult(label: prepared.title, order: prepared.order, beforeRestoreID: before)
    }

    /// How many files differ between the project now and checkpoint `id`: sources, assets and `Packages.resolved`
    /// that are changed, added or removed since.
    public func diffCount(id: Int) throws -> Int {
        guard exists(id) else { throw AgentSnapshotError.notFound(id) }
        let prepared = try prepare(id, stagingAssets: false)
        let dir = directory(id)
        let current = try store.load(projectID).fileOrder
        var differing = 0
        let sourceNames = Set(current).union(prepared.order)
        for name in sourceNames {
            let now = current.contains(name) ? try? store.read(file: name, in: projectID) : nil
            let then = prepared.sources.first { $0.name == name }?.contents
            if now != then { differing += 1 }
        }
        guard prepared.isFull else { return differing }
        differing += Self.differences(between: assetsDirectory, and: dir.appendingPathComponent(ProjectAssetStore.folderName))
        let thenPackages = dir.appendingPathComponent(PackagesResolved.fileName)
        differing += Self.filesDiffer(packagesFile, thenPackages) ? 1 : 0
        if let settings = prepared.settings {
            let project = try store.load(projectID)
            differing += Settings(build: project.build, allowedDomains: project.allowedDomains, origin: project.origin, assetOrder: project.assetOrder) == settings ? 0 : 1
            differing += Self.filesDiffer(notesFile, dir.appendingPathComponent(ProjectNotes.fileName)) ? 1 : 0
        }
        return differing
    }

    private struct Prepared {
        let title: String
        let order: [String]
        let sources: [(name: String, contents: String)]
        /// Written by a build that records assets and packages; older checkpoints hold sources only.
        let isFull: Bool
        let stagedAssets: URL?
        let packages: Data?
        /// Set only for a checkpoint that covers settings; `notes` is then nil when there were none.
        var settings: Settings? = nil
        var notes: Data? = nil
    }

    /// Reads and validates everything a restore will write. Nothing in the project changes.
    private func prepare(_ n: Int, stagingAssets: Bool = true) throws -> Prepared {
        let dir = directory(n)
        let order: [String]
        do {
            order = try JSONDecoder().decode([String].self, from: Data(contentsOf: dir.appendingPathComponent(Self.orderFileName)))
        } catch { throw AgentSnapshotError.corrupt("order.json: \(error.localizedDescription)") }
        var sources: [(name: String, contents: String)] = []
        for name in order {
            try ProjectStore.validateFileName(name, existing: sources.map(\.name))
            sources.append((name, try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)))
        }
        let isFull = hasMeta(n)
        let title = Checkpoint(id: n, meta: meta(of: n)).title
        guard isFull else { return Prepared(title: title, order: order, sources: sources, isFull: false, stagedAssets: nil, packages: nil) }
        let packagesURL = dir.appendingPathComponent(PackagesResolved.fileName)
        let packages = FileManager.default.fileExists(atPath: packagesURL.path) ? try Data(contentsOf: packagesURL) : nil
        let settingsURL = dir.appendingPathComponent(Self.settingsFileName)
        var settings: Settings?
        var notes: Data?
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            do { settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsURL)) } catch {
                throw AgentSnapshotError.corrupt("\(Self.settingsFileName): \(error.localizedDescription)")
            }
            let notesURL = dir.appendingPathComponent(ProjectNotes.fileName)
            notes = FileManager.default.fileExists(atPath: notesURL.path) ? try Data(contentsOf: notesURL) : nil
        }
        let staged = stagingAssets ? try stageAssets(from: dir.appendingPathComponent(ProjectAssetStore.folderName)) : nil
        return Prepared(title: title, order: order, sources: sources, isFull: true, stagedAssets: staged, packages: packages,
                        settings: settings, notes: notes)
    }

    private func apply(_ prepared: Prepared) throws {
        let fm = FileManager.default
        _ = try store.replaceSources(of: projectID, with: prepared.sources)
        guard prepared.isFull else { return }
        if let staged = prepared.stagedAssets {
            if fm.fileExists(atPath: assetsDirectory.path) {
                _ = try fm.replaceItemAt(assetsDirectory, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: assetsDirectory)
            }
        } else if fm.fileExists(atPath: assetsDirectory.path) {
            try fm.removeItem(at: assetsDirectory)
        }
        if let packages = prepared.packages {
            try packages.write(to: packagesFile, options: .atomic)
        } else if fm.fileExists(atPath: packagesFile.path) {
            try fm.removeItem(at: packagesFile)
        }
        if let settings = prepared.settings {
            if let notes = prepared.notes {
                try fm.createDirectory(at: notesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try notes.write(to: notesFile, options: .atomic)
            } else if fm.fileExists(atPath: notesFile.path) {
                try fm.removeItem(at: notesFile)
            }
            try store.setBuildSettings(projectID, settings.build)
            try store.setAllowedDomains(projectID, settings.allowedDomains)
            try store.setOrigin(projectID, settings.origin)
            if let order = settings.assetOrder { try store.setAssetOrder(projectID, order) }
        }
        _ = try store.load(projectID)  // reconciles assetOrder with the restored folder
    }

    // MARK: Assets

    /// Clones the project's assets into `destination` (not created when there are none). Throws on a link, an odd kind of
    /// entry or a tree deeper than `AssetPath.maxDepth`; the downloads' scratch folder is skipped.
    private func cloneAssets(to destination: URL) throws {
        guard FileManager.default.fileExists(atPath: assetsDirectory.path) else { return }
        let tree = try AssetTree.read(assetsDirectory)
        guard !tree.isEmpty else { return }
        try tree.clone(from: assetsDirectory, to: destination)
    }

    /// A copy of a checkpoint's assets beside the project's folder, ready to swap in; nil when the checkpoint has none.
    /// The swap replaces the whole folder, so anything not in the checkpoint, folders included, goes away.
    private func stageAssets(from source: URL) throws -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return nil }
        let tree = try AssetTree.read(source)
        let staging = assetsDirectory.deletingLastPathComponent().appendingPathComponent("Assets.restore-\(UUID().uuidString)")
        do {
            try tree.clone(from: source, to: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return staging
    }

    /// The files and folders of an `Assets/` tree by relative path, read without following links.
    private struct AssetTree {
        let folders: [String]
        let files: [String]
        var isEmpty: Bool { folders.isEmpty && files.isEmpty }

        /// Throws `corrupt` for a symbolic link, any entry that is neither a regular file nor a folder, or a path deeper than
        /// `AssetPath.maxDepth`, and rethrows any error listing or inspecting an entry, so an unreadable folder fails the
        /// backup or restore instead of reading as an empty one. Entries are cloned as they are: names are not re-validated,
        /// so a stray file `list()` ignores is still part of the backup.
        static func read(_ root: URL) throws -> AssetTree {
            var folders: [String] = [], files: [String] = []
            try walk(root, relativeTo: "", folders: &folders, files: &files)
            return AssetTree(folders: folders.sorted(), files: files.sorted())
        }

        private static func walk(_ directory: URL, relativeTo prefix: String, folders: inout [String], files: inout [String]) throws {
            let fm = FileManager.default
            for name in try fm.contentsOfDirectory(atPath: directory.path) {
                let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if relative == ProjectAssetStore.tempFolderName { continue }
                guard relative.split(separator: "/").count <= AssetPath.maxDepth else {
                    throw AgentSnapshotError.corrupt("\(relative) in Assets is nested too deep")
                }
                let url = directory.appendingPathComponent(name)
                switch try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType {
                case .typeDirectory?:
                    folders.append(relative)
                    try walk(url, relativeTo: relative, folders: &folders, files: &files)
                case .typeRegular?: files.append(relative)
                default: throw AgentSnapshotError.corrupt("\(relative) in Assets isn't a plain file or folder")
                }
            }
        }

        /// Creates `destination` with every folder (parents first) and a copy-on-write clone of every file.
        func clone(from source: URL, to destination: URL) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for folder in folders { try fm.createDirectory(at: destination.appendingPathComponent(folder), withIntermediateDirectories: true) }
            for file in files {
                try AgentSnapshotStore.clone(source.appendingPathComponent(file), to: destination.appendingPathComponent(file))
            }
        }
    }

    /// Copy-on-write clone, so unchanged files cost no disk; falls back to a copy where the volume can't clone.
    private static func clone(_ source: URL, to destination: URL) throws {
        if clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 { return }
        guard errno == ENOTSUP || errno == EXDEV else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private static func filesDiffer(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        switch (fm.fileExists(atPath: a.path), fm.fileExists(atPath: b.path)) {
        case (false, false): return false
        case (true, true): return !fm.contentsEqual(atPath: a.path, andPath: b.path)
        default: return true
        }
    }

    /// Files that differ between two asset trees: changed, added or removed, at any depth. A folder with no files in it that
    /// exists on one side only counts once, so creating or deleting an empty folder shows as a change.
    private static func differences(between a: URL, and b: URL) -> Int {
        let left = (try? AssetTree.read(a)) ?? AssetTree(folders: [], files: [])
        let right = (try? AssetTree.read(b)) ?? AssetTree(folders: [], files: [])
        let files = Set(left.files).union(right.files)
        var differing = files.filter { filesDiffer(a.appendingPathComponent($0), b.appendingPathComponent($0)) }.count
        func isEmpty(_ folder: String, in tree: AssetTree) -> Bool { !tree.files.contains { $0.hasPrefix(folder + "/") } }
        let onlyLeft = Set(left.folders).subtracting(right.folders).filter { isEmpty($0, in: left) }
        let onlyRight = Set(right.folders).subtracting(left.folders).filter { isEmpty($0, in: right) }
        differing += onlyLeft.count + onlyRight.count
        return differing
    }

    // MARK: Removing

    /// Removes one checkpoint; an absent one is not an error.
    public func remove(n: Int) throws {  // `n` is an id
        let dir = directory(n)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.removeItem(at: dir)
    }

    /// Deletes a manual checkpoint by hand. Agent and before-restore ones age out instead.
    public func delete(id: Int) throws {
        guard exists(id) else { throw AgentSnapshotError.notFound(id) }
        guard meta(of: id).kind == .manual else { throw AgentSnapshotError.notDeletable(id) }
        try remove(n: id)
    }

    /// Keeps the newest `keepAgent` agent checkpoints and the newest `keepOther` manual or before-restore ones; each
    /// group drops its own oldest. A protected checkpoint is never dropped.
    public func prune(keepAgent: Int = Self.agentKept, keepOther: Int = Self.otherKept, protecting: Set<Int> = []) throws {
        removeTempDirectories()
        let entries = list().reversed()  // oldest first
        for (group, cap) in [(entries.filter { $0.meta.kind == .agent }, keepAgent), (entries.filter { $0.meta.kind != .agent }, keepOther)] {
            for old in group.dropLast(max(cap, 0)) where !protecting.contains(old.id) { try remove(n: old.id) }
        }
    }

    /// Removes the chat's agent checkpoints. Project-level ones stay: they outlive every chat.
    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }

    private func removeTempDirectories() {
        for directory in [root, projectRoot] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where name.hasPrefix(Self.tempPrefix) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}
