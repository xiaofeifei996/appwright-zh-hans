import Foundation

/// File-backed project store rooted at `Documents/Projects`. Root, UUID and clock are injected.
public struct ProjectStore {
    public static let manifestName = "project.json"
    public static let lastBuildName = "last-build.json"
    public static let lastLaunchName = "last-launch.json"
    static let bundlePrefix = "studio.blackpaw.guest.p"

    public let root: URL
    private let makeUUID: () -> UUID
    private let now: () -> Date
    /// Called after a project is created, renamed, re-iconed or deleted, so what mirrors the project list (the
    /// Shortcuts and Spotlight app parameters) can refresh without the store knowing about it.
    private let didChangeProjects: @Sendable () -> Void
    /// The global default SDK, read when a project is created so the project keeps it from then on.
    private let defaultSDKVersion: @Sendable () -> String

    public init(root: URL, makeUUID: @escaping () -> UUID = UUID.init, now: @escaping () -> Date = Date.init,
                didChangeProjects: @escaping @Sendable () -> Void = {},
                defaultSDKVersion: @escaping @Sendable () -> String = { BuildSettings.legacySDKVersion }) {
        self.didChangeProjects = didChangeProjects
        self.defaultSDKVersion = defaultSDKVersion
        self.root = root
        self.makeUUID = makeUUID
        self.now = now
    }

    // MARK: Projects

    /// `isAutomaticName` marks a placeholder name the agent may replace (see `applyAgentName`).
    public func create(name: String, isAutomaticName: Bool = false, template: ProjectTemplate = .blank) throws -> Project {
        let trimmed = try Self.validName(name)
        let id = makeUUID()
        let project = Project(id: id, name: trimmed, displayName: trimmed,
                              bundleID: Self.bundleID(for: id),
                              fileOrder: template.files.map(\.name),
                              nameIsAutomatic: isAutomaticName, template: template,
                              build: BuildSettings.default.withSDKVersion(defaultSDKVersion()))
        let dir = directory(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in template.files {
            try Data(file.contents.utf8).write(to: dir.appendingPathComponent(file.name), options: .atomic)
        }
        try saveManifest(project)
        didChangeProjects()
        return project
    }

    /// The listed projects that build against this SDK version.
    public func projects(usingSDK version: String) -> [Project] {
        list().projects.filter { $0.build.sdkVersion == version }
    }

    /// The bundle ID a project with this id gets: the prefix and the id's first 8 hex digits.
    static func bundleID(for id: UUID) -> String {
        bundlePrefix + id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    /// The listed project with exactly this bundle ID, if any.
    public func project(withBundleID bundleID: String) -> Project? {
        list().projects.first { $0.bundleID == bundleID }
    }

    /// Makes a fully written folder (sources, `Assets/`, notes, packages) the project `project`: writes its manifest
    /// there, then renames the folder into the projects folder. `staged` must be on the same volume as `root`.
    @discardableResult
    public func adoptStaged(at staged: URL, project: Project) throws -> Project {
        try Self.encoder.encode(project).write(to: staged.appendingPathComponent(Self.manifestName), options: .atomic)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: staged, to: directory(project.id))
        didChangeProjects()
        return project
    }

    /// Projects sorted by name; directories with a missing or corrupt manifest are reported, not thrown. A projects
    /// folder that doesn't exist is simply no projects; one that exists but can't be read sets `readError`, so
    /// callers that act on "no project matches" (the orphan sweep) can tell that apart from an empty store.
    public func list() -> ProjectListing {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        } catch {
            let missing = Self.isMissingFile(error)
            return ProjectListing(readError: missing ? nil : error, isRootMissing: missing)
        }
        var projects: [Project] = []
        var skipped: [URL] = []
        for dir in entries where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if let p = try? readManifest(in: dir) { projects.append(p) } else { skipped.append(dir) }
        }
        projects.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return ProjectListing(projects: projects, skipped: skipped.sorted { $0.path < $1.path })
    }

    private static func isMissingFile(_ error: Error) -> Bool {
        let e = error as NSError
        switch (e.domain, e.code) {
        case (NSCocoaErrorDomain, NSFileNoSuchFileError), (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
             (NSPOSIXErrorDomain, Int(ENOENT)): return true
        default: return false
        }
    }

    /// Loads a project, reconciling `fileOrder` with the `.swift` files on disk and persisting any change.
    public func load(_ id: UUID) throws -> Project {
        var project = try readManifest(in: directory(id))
        let onDisk = try swiftFiles(in: directory(id))
        var order = project.fileOrder.filter(onDisk.contains)
        order += onDisk.filter { !order.contains($0) }.sorted()
        let assets = assetStore(for: id)
        assets.purgeTemp(now: now())
        let assetsOnDisk = assets.list().map(\.name)
        var assetOrder = project.assetOrder.filter(assetsOnDisk.contains)
        assetOrder += assetsOnDisk.filter { !assetOrder.contains($0) }.sorted()
        if order != project.fileOrder || assetOrder != project.assetOrder {
            project.fileOrder = order
            project.assetOrder = assetOrder
            try saveManifest(project)
        }
        return project
    }

    /// The project's `Assets/` folder. Writes and deletes through it keep `project.json`'s `assetOrder` current.
    public func assetStore(for id: UUID) -> ProjectAssetStore {
        ProjectAssetStore(directory: directory(id).appendingPathComponent(ProjectAssetStore.folderName),
                          tempDirectory: directory(id).appendingPathComponent(ProjectAssetStore.tempFolderName))
    }

    /// The project's `Attachments/` folder: files the user showed the agent. Never bundled, never part of the asset quota.
    public func attachmentStore(for id: UUID) -> ProjectAttachmentStore {
        ProjectAttachmentStore(directory: directory(id).appendingPathComponent(ProjectAttachmentStore.folderName))
    }

    public func rename(_ id: UUID, to name: String) throws -> Project {
        var project = try load(id)
        let trimmed = try Self.validName(name)
        project.name = trimmed
        project.displayName = trimmed
        project.nameIsAutomatic = false
        try saveManifest(project)
        didChangeProjects()
        return project
    }

    /// Gives the project the agent's name, only while the name is still the automatic placeholder. A name the user
    /// typed, or one the agent already replaced, is never overwritten. Returns whether the name changed.
    public func applyAgentName(_ id: UUID, _ name: String) throws -> Bool {
        var project = try load(id)
        guard project.nameIsAutomatic else { return false }
        let trimmed = try Self.validName(name)
        project.name = trimmed
        project.displayName = trimmed
        project.nameIsAutomatic = false
        try saveManifest(project)
        didChangeProjects()
        return true
    }

    public func setIcon(_ id: UUID, _ icon: AppIcon) throws -> Project {
        var project = try load(id)
        project.icon = icon
        try saveManifest(project)
        didChangeProjects()
        return project
    }

    /// Replaces the project's compiler settings. Saving identical settings writes nothing, so an older manifest stays
    /// as it is until a setting actually changes.
    @discardableResult
    public func setBuildSettings(_ id: UUID, _ settings: BuildSettings) throws -> Project {
        var project = try load(id)
        guard project.build != settings else { return project }
        project.build = settings
        try saveManifest(project)
        didChangeProjects()
        return project
    }

    /// Adds a normalized domain to the project's approved list; approving one twice keeps a single entry.
    @discardableResult
    public func approveDomain(_ domain: String, in id: UUID) throws -> Project {
        var project = try load(id)
        guard !project.allowedDomains.contains(domain) else { return project }
        project.allowedDomains.append(domain)
        try saveManifest(project)
        return project
    }

    /// Sets the asset display order. Names not on disk are dropped and assets not named are appended, as `load` does.
    @discardableResult
    public func setAssetOrder(_ id: UUID, _ order: [String]) throws -> Project {
        var project = try load(id)
        guard project.assetOrder != order else { return project }
        project.assetOrder = order
        try saveManifest(project)
        return try load(id)
    }

    /// Records (or clears) where the project's content was imported from.
    @discardableResult
    public func setOrigin(_ id: UUID, _ origin: ProjectOrigin?) throws -> Project {
        var project = try load(id)
        guard project.origin != origin else { return project }
        project.origin = origin
        try saveManifest(project)
        return project
    }

    /// Replaces the approved list as a whole (restoring a checkpoint, replacing a project on import).
    @discardableResult
    public func setAllowedDomains(_ id: UUID, _ domains: [String]) throws -> Project {
        var project = try load(id)
        guard project.allowedDomains != domains else { return project }
        project.allowedDomains = domains
        try saveManifest(project)
        return project
    }

    @discardableResult
    public func removeDomain(_ domain: String, from id: UUID) throws -> Project {
        var project = try load(id)
        project.allowedDomains.removeAll { $0 == domain }
        try saveManifest(project)
        return project
    }

    public func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: directory(id))
        didChangeProjects()
    }

    // MARK: Files

    public func addFile(_ id: UUID, name: String, contents: String = "") throws -> Project {
        var project = try load(id)
        try Self.validateFileName(name, existing: project.fileOrder)
        try Data(contents.utf8).write(to: directory(id).appendingPathComponent(name), options: .atomic)
        project.fileOrder.append(name)
        try saveManifest(project)
        return project
    }

    public func renameFile(_ id: UUID, from old: String, to new: String) throws -> Project {
        var project = try load(id)
        guard let index = project.fileOrder.firstIndex(of: old) else { throw ProjectStoreError.fileNotFound(old) }
        try Self.validateFileName(new, existing: project.fileOrder.filter { $0 != old })
        let dir = directory(id)
        try FileManager.default.moveItem(at: dir.appendingPathComponent(old), to: dir.appendingPathComponent(new))
        project.fileOrder[index] = new
        try saveManifest(project)
        return project
    }

    public func deleteFile(_ id: UUID, name: String) throws -> Project {
        var project = try load(id)
        guard let index = project.fileOrder.firstIndex(of: name) else { throw ProjectStoreError.fileNotFound(name) }
        try FileManager.default.removeItem(at: directory(id).appendingPathComponent(name))
        project.fileOrder.remove(at: index)
        try saveManifest(project)
        return project
    }

    /// Persists a new file order. `order` must be exactly a permutation of the current files.
    public func reorderFiles(projectID id: UUID, order: [String]) throws -> Project {
        var project = try load(id)
        guard order.count == project.fileOrder.count, Set(order) == Set(project.fileOrder) else {
            throw ProjectStoreError.invalidFileOrder
        }
        project.fileOrder = order
        try saveManifest(project)
        return project
    }

    public func read(file: String, in id: UUID) throws -> String {
        try Self.validateFileName(file, existing: [])
        return try String(contentsOf: directory(id).appendingPathComponent(file), encoding: .utf8)
    }

    public func write(file: String, contents: String, in id: UUID) throws {
        try Self.validateFileName(file, existing: [])
        try Data(contents.utf8).write(to: directory(id).appendingPathComponent(file), options: .atomic)
    }

    /// Makes the project exactly `sources`: writes every file, removes `.swift` files not listed, and saves the
    /// manifest last with the new order. Every name is validated first, so nothing is touched if one is bad.
    @discardableResult
    public func replaceSources(of id: UUID, with sources: [(name: String, contents: String)]) throws -> Project {
        var accepted: [String] = []
        for source in sources {
            try Self.validateFileName(source.name, existing: accepted)
            accepted.append(source.name)
        }
        var project = try readManifest(in: directory(id))
        let dir = directory(id)
        // On a case-insensitive volume a write keeps an existing file's spelling, and the stale pass below would
        // then delete it as "not listed". Give such a file the requested spelling first (via a temp name, since a
        // case-only move can collide with itself).
        let existing = try swiftFiles(in: dir)
        for source in sources where !existing.contains(source.name) {
            guard let other = existing.first(where: { $0.caseInsensitiveCompare(source.name) == .orderedSame }) else { continue }
            let temp = dir.appendingPathComponent(".replace-\(UUID().uuidString).tmp")
            try FileManager.default.moveItem(at: dir.appendingPathComponent(other), to: temp)
            try FileManager.default.moveItem(at: temp, to: dir.appendingPathComponent(source.name))
        }
        for source in sources {
            try Data(source.contents.utf8).write(to: dir.appendingPathComponent(source.name), options: .atomic)
        }
        for stale in try swiftFiles(in: dir) where !accepted.contains(stale) {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(stale))
        }
        project.fileOrder = accepted
        try saveManifest(project)
        return project
    }

    /// Copies the project's files into `destination` and returns the copies in `fileOrder` order.
    public func snapshotSources(of id: UUID, to destination: URL) throws -> [URL] {
        let project = try load(id)
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        return try project.fileOrder.map { name in
            let target = destination.appendingPathComponent(name)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: directory(id).appendingPathComponent(name), to: target)
            return target
        }
    }

    // MARK: Last build

    public func lastBuild(_ id: UUID) throws -> LastBuild? {
        let url = directory(id).appendingPathComponent(Self.lastBuildName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(LastBuild.self, from: Data(contentsOf: url))
    }

    public func saveLastBuild(_ build: LastBuild, for id: UUID) throws {
        try Self.encoder.encode(build).write(to: directory(id).appendingPathComponent(Self.lastBuildName), options: .atomic)
    }

    // MARK: Last launch

    private struct LaunchStamp: Codable { let launchedAt: Date }

    /// When the project's installed app was last launched, or nil if never (or the sidecar is unreadable).
    public func lastLaunch(_ id: UUID) -> Date? {
        let url = directory(id).appendingPathComponent(Self.lastLaunchName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? Self.decoder.decode(LaunchStamp.self, from: data))?.launchedAt
    }

    public func saveLastLaunch(_ id: UUID, at date: Date) throws {
        try Self.encoder.encode(LaunchStamp(launchedAt: date))
            .write(to: directory(id).appendingPathComponent(Self.lastLaunchName), options: .atomic)
    }

    // MARK: Internals

    public func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    private func readManifest(in dir: URL) throws -> Project {
        try Self.decoder.decode(Project.self, from: Data(contentsOf: dir.appendingPathComponent(Self.manifestName)))
    }

    private func saveManifest(_ project: Project) throws {
        try Self.encoder.encode(project).write(
            to: directory(project.id).appendingPathComponent(Self.manifestName), options: .atomic)
    }

    private func swiftFiles(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix(".") }
    }

    static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.emptyName }
        return trimmed
    }

    static func validateFileName(_ name: String, existing: [String]) throws {
        let stem = name.dropLast(".swift".count)
        guard name.hasSuffix(".swift"), !stem.isEmpty,
              !name.hasPrefix("."), !name.contains("/"), !name.contains(".."),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw ProjectStoreError.invalidFileName(name) }
        if existing.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ProjectStoreError.duplicateFileName(name)
        }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
