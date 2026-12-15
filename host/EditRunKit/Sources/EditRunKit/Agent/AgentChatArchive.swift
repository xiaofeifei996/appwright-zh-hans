import Foundation

public enum AgentChatArchiveError: Error, Equatable, Sendable {
    /// There is no active `thread.json` to archive.
    case noActiveThread
    /// The archive already holds a chat with this id (or one is half-written).
    case alreadyArchived
    /// There is no archived chat with this id.
    case unknownChat
    /// Restoring needs an empty active slot, and `thread.json` is there.
    case activeSlotOccupied
}

/// A project's past chats, under `agent/history/<id>/`. The active chat stays in `agent/` (`thread.json`,
/// `meta.json`, `snapshots/`); this type only moves whole chats between there and `history/`.
///
/// Every operation is a handful of same-volume renames, ordered so a crash at any point leaves the chat whole in
/// exactly one place or in a work folder that `recover()` finishes. Nothing here copies, and nothing deletes a
/// `thread.json` except `delete(id:)` on a chat the user asked to delete.
///
/// - archive: `history/.tmp-<id>/` gets `meta.json`, then `thread.json` moves in (the commit point), then the
///   snapshots, the active meta goes, and the folder is renamed to `<id>`.
/// - restore: `history/<id>` is renamed to `agent/.restoring-<id>` (the commit point), then its parts move into the
///   active slot.
/// - delete: `history/<id>` is renamed to `history/.trash-<id>`, then removed.
public struct AgentChatArchive {
    static let threadName = "thread.json"
    static let metaName = "meta.json"
    static let snapshotsName = "snapshots"
    static let historyName = "history"
    static let tempPrefix = ".tmp-"
    static let restoringPrefix = ".restoring-"
    static let trashPrefix = ".trash-"

    private let agent: URL

    public init(store: ProjectStore, projectID: UUID) {
        agent = store.directory(projectID).appendingPathComponent("agent")
    }

    private var history: URL { agent.appendingPathComponent(Self.historyName) }
    private func archived(_ id: UUID) -> URL { history.appendingPathComponent(id.uuidString) }
    private func part(_ name: String, of dir: URL) -> URL { dir.appendingPathComponent(name) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func move(_ source: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: source, to: destination)
    }

    // MARK: Active meta

    public func activeMeta() -> AgentChatMeta? { AgentChatMeta.read(part(Self.metaName, of: agent)) }

    public func writeActiveMeta(_ meta: AgentChatMeta) throws { try meta.write(to: part(Self.metaName, of: agent)) }

    // MARK: Operations

    /// Moves the active chat into `history/<meta.id>` and leaves the active slot empty.
    public func archiveActive(meta: AgentChatMeta) throws {
        recover()
        guard exists(part(Self.threadName, of: agent)) else { throw AgentChatArchiveError.noActiveThread }
        let temp = history.appendingPathComponent(Self.tempPrefix + meta.id.uuidString)
        guard !exists(archived(meta.id)), !exists(temp) else { throw AgentChatArchiveError.alreadyArchived }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        do {
            try meta.write(to: part(Self.metaName, of: temp))
            try move(part(Self.threadName, of: agent), to: part(Self.threadName, of: temp)) // commit point
        } catch {
            // Not committed: the chat is still active, and the temp folder holds no thread.
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        finishArchive(temp, id: meta.id)
    }

    /// Makes the archived chat active. Throws `activeSlotOccupied` if there is an active `thread.json`.
    public func restore(id: UUID) throws {
        recover()
        let source = archived(id)
        guard exists(source) else { throw AgentChatArchiveError.unknownChat }
        guard !exists(part(Self.threadName, of: agent)) else { throw AgentChatArchiveError.activeSlotOccupied }
        // Whatever is left in the empty slot belongs to no chat (a first request killed before its thread was saved).
        try? FileManager.default.removeItem(at: part(Self.snapshotsName, of: agent))
        try? FileManager.default.removeItem(at: part(Self.metaName, of: agent))
        let working = agent.appendingPathComponent(Self.restoringPrefix + id.uuidString)
        guard !exists(working) else { throw AgentChatArchiveError.activeSlotOccupied }
        try move(source, to: working) // commit point
        finishRestore(working)
    }

    public func delete(id: UUID) throws {
        recover()
        let source = archived(id)
        guard exists(source) else { return }
        let trash = history.appendingPathComponent(Self.trashPrefix + id.uuidString)
        try move(source, to: trash)
        try FileManager.default.removeItem(at: trash)
    }

    /// Sets a chat's title, in the active slot if it is the active chat, else in the archive. A generated title never
    /// replaces one the user typed. Returns whether a title was written.
    @discardableResult
    public func setTitle(id: UUID, title: String, source: TitleSource) throws -> Bool {
        recover()
        if var active = activeMeta(), active.id == id {
            guard Self.mayReplaceTitle(of: active, with: source) else { return false }
            (active.title, active.titleSource) = (title, source)
            try writeActiveMeta(active)
            return true
        }
        guard var meta = archivedMeta(id) else { return false }
        guard Self.mayReplaceTitle(of: meta, with: source) else { return false }
        (meta.title, meta.titleSource) = (title, source)
        try meta.write(to: part(Self.metaName, of: archived(id)))
        return true
    }

    private static func mayReplaceTitle(of meta: AgentChatMeta, with source: TitleSource) -> Bool {
        meta.titleSource != .user || source == .user
    }

    // MARK: Listing

    /// Whether the history holds a chat with this id.
    public func contains(id: UUID) -> Bool {
        recover()
        return exists(part(Self.threadName, of: archived(id)))
    }

    /// The archived chats, newest first. Reads only the meta files; a chat without one has it rebuilt from its thread.
    public func list() -> [AgentChatMeta] {
        recover()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: history.path)) ?? []
        return names.compactMap { UUID(uuidString: $0) }.compactMap(archivedMeta)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The meta of an archived chat, repaired from its thread when missing or damaged. Nil if there is no chat.
    private func archivedMeta(_ id: UUID) -> AgentChatMeta? {
        let dir = archived(id)
        let threadURL = part(Self.threadName, of: dir)
        let metaURL = part(Self.metaName, of: dir)
        guard exists(threadURL) else { return nil }
        if var meta = AgentChatMeta.read(metaURL) {
            if meta.id != id { meta.id = id; try? meta.write(to: metaURL) }
            return meta
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: threadURL.path)[.modificationDate] as? Date) ?? Date()
        let repaired: AgentChatMeta
        if let data = try? AgentThreadCodec.read(from: threadURL), let thread = try? AgentThreadCodec.decode(data) {
            repaired = .derived(from: thread, id: id, keeping: nil, now: modified)
        } else {
            repaired = AgentChatMeta(id: id, createdAt: modified, updatedAt: modified, requestCount: 0)
        }
        try? repaired.write(to: metaURL)
        return repaired
    }

    // MARK: Recovery

    /// Finishes or undoes any operation a crash interrupted. Best effort, and safe to run any number of times; a step
    /// that fails is retried by the next call. Never removes a `thread.json`.
    public func recover() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: history.path)) ?? [] {
            let url = history.appendingPathComponent(name)
            if name.hasPrefix(Self.trashPrefix) {
                try? fm.removeItem(at: url)
            } else if name.hasPrefix(Self.tempPrefix), let id = UUID(uuidString: String(name.dropFirst(Self.tempPrefix.count))) {
                if exists(part(Self.threadName, of: url)) { finishArchive(url, id: id) } else { try? fm.removeItem(at: url) }
            }
        }
        for name in (try? fm.contentsOfDirectory(atPath: agent.path)) ?? [] where name.hasPrefix(Self.restoringPrefix) {
            guard let id = UUID(uuidString: String(name.dropFirst(Self.restoringPrefix.count))) else { continue }
            recoverRestore(agent.appendingPathComponent(name), id: id)
        }
    }

    private func recoverRestore(_ working: URL, id: UUID) {
        let hasThread = exists(part(Self.threadName, of: working))
        let activeThread = exists(part(Self.threadName, of: agent))
        switch (hasThread, activeThread) {
        case (true, false), (false, true):
            finishRestore(working)
        case (true, true):
            // Another chat took the slot: the half-restored one goes back where it was.
            if !exists(archived(id)) {
                try? FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                try? move(working, to: archived(id))
            }
        case (false, false):
            break
        }
    }

    /// The tail of an archive whose thread is already in `temp`.
    private func finishArchive(_ temp: URL, id: UUID) {
        let fm = FileManager.default
        if !exists(part(Self.threadName, of: agent)) {
            let active = part(Self.snapshotsName, of: agent)
            if exists(active), !exists(part(Self.snapshotsName, of: temp)) { try? move(active, to: part(Self.snapshotsName, of: temp)) }
            try? fm.removeItem(at: part(Self.metaName, of: agent))
        }
        if !exists(archived(id)) { try? move(temp, to: archived(id)) }
    }

    /// The tail of a restore whose chat folder is already `working`: each part that is still there moves into place.
    private func finishRestore(_ working: URL) {
        let fm = FileManager.default
        for name in [Self.threadName, Self.snapshotsName] {
            let source = part(name, of: working), destination = part(name, of: agent)
            if exists(source), !exists(destination) { try? move(source, to: destination) }
        }
        let meta = part(Self.metaName, of: working)
        if exists(meta) {
            try? fm.removeItem(at: part(Self.metaName, of: agent)) // a stale one of the previous occupant
            try? move(meta, to: part(Self.metaName, of: agent))
        }
        if ((try? fm.contentsOfDirectory(atPath: working.path)) ?? ["?"]).isEmpty { try? fm.removeItem(at: working) }
    }
}
