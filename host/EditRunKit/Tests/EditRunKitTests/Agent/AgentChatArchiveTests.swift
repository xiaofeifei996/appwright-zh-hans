import Testing
import Foundation
@testable import EditRunKit

// MARK: Fixture

/// A project's `agent/` folder, laid out by hand so every intermediate state of archive and restore can be built
/// without the code under test.
private struct Rig {
    let store: ProjectStore
    let project: Project
    let archive: AgentChatArchive
    let id = UUID()

    var agent: URL { store.directory(project.id).appendingPathComponent("agent") }
    var history: URL { agent.appendingPathComponent("history") }
    var archived: URL { history.appendingPathComponent(id.uuidString) }
    var tmp: URL { history.appendingPathComponent(".tmp-\(id.uuidString)") }
    var restoring: URL { agent.appendingPathComponent(".restoring-\(id.uuidString)") }
    var trash: URL { history.appendingPathComponent(".trash-\(id.uuidString)") }

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
        archive = AgentChatArchive(store: store, projectID: project.id)
    }

    // The chat's three parts, with distinctive bytes.
    static let thread = Data("THREAD-BYTES".utf8)
    static let snapshotFile = Data("SNAPSHOT-BYTES".utf8)
    func meta(title: String? = "A Chat", updated: TimeInterval = 100) -> AgentChatMeta {
        AgentChatMeta(id: id, title: title, titleSource: .prompt, createdAt: Date(timeIntervalSince1970: 1),
                      updatedAt: Date(timeIntervalSince1970: updated), requestCount: 2)
    }

    func put(thread inside: URL) throws {
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Self.thread.write(to: inside.appendingPathComponent("thread.json"))
    }
    func put(meta inside: URL) throws { try meta().write(to: inside.appendingPathComponent("meta.json")) }
    func put(snapshots inside: URL) throws {
        let dir = inside.appendingPathComponent("snapshots/1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.snapshotFile.write(to: dir.appendingPathComponent("ContentView.swift"))
    }
    func putAll(in dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try put(thread: dir); try put(meta: dir); try put(snapshots: dir)
    }

    func exists(_ url: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }
    func data(_ url: URL, _ name: String) -> Data? { try? Data(contentsOf: url.appendingPathComponent(name)) }

    /// Where the chat's thread bytes are: the active slot, the archive, both or neither.
    var threadCopies: (active: Bool, archived: Bool) {
        (data(agent, "thread.json") == Self.thread, data(archived, "thread.json") == Self.thread)
    }
    func isComplete(at dir: URL) -> Bool {
        data(dir, "thread.json") == Self.thread && AgentChatMeta.read(dir.appendingPathComponent("meta.json"))?.id == id
            && data(dir, "snapshots/1/ContentView.swift") == Self.snapshotFile
    }
    var strayWorkFolders: [String] {
        let inAgent = (try? FileManager.default.contentsOfDirectory(atPath: agent.path)) ?? []
        let inHistory = (try? FileManager.default.contentsOfDirectory(atPath: history.path)) ?? []
        return (inAgent + inHistory).filter { $0.hasPrefix(".tmp-") || $0.hasPrefix(".restoring-") || $0.hasPrefix(".trash-") }
    }
}

private func thread(requests count: Int) -> AgentThread {
    var thread = AgentThread.new(model: "m")
    thread.requests = (0..<count).map {
        AgentRequestSummary(index: $0, prompt: "p", firstMessageIndex: $0 * 2, outcome: "done", outcomeDetail: nil, usage: TokenUsage(),
                            costUSD: nil, filesChanged: [], log: [], startedAt: Date(timeIntervalSince1970: Double($0) * 10), wallTimeSeconds: 1)
    }
    return thread
}

// MARK: Tests

@Suite struct AgentChatArchiveTests {
    @Test func archiveMovesThreadSnapshotsAndMetaIntoHistory() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.agent)
        try rig.archive.archiveActive(meta: rig.meta())

        #expect(rig.isComplete(at: rig.archived))
        #expect(!rig.exists(rig.agent, "thread.json"))
        #expect(!rig.exists(rig.agent, "meta.json"))
        #expect(!rig.exists(rig.agent, "snapshots"))
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func archiveWithoutSnapshotsStillArchivesTheThread() throws {
        let rig = try Rig()
        try rig.put(thread: rig.agent)
        try rig.archive.archiveActive(meta: rig.meta())
        #expect(rig.data(rig.archived, "thread.json") == Rig.thread)
        #expect(!rig.exists(rig.archived, "snapshots"))
    }

    @Test func archiveWithNoActiveThreadThrowsAndChangesNothing() throws {
        let rig = try Rig()
        #expect(throws: AgentChatArchiveError.noActiveThread) { try rig.archive.archiveActive(meta: rig.meta()) }
        #expect(!FileManager.default.fileExists(atPath: rig.history.path))
    }

    @Test func restorePutsEverythingBackByteIdentical() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        try rig.archive.restore(id: rig.id)

        #expect(rig.isComplete(at: rig.agent))
        #expect(!FileManager.default.fileExists(atPath: rig.archived.path))
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func archiveThenRestoreRoundTrips() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.agent)
        try rig.archive.archiveActive(meta: rig.meta())
        try rig.archive.restore(id: rig.id)
        #expect(rig.isComplete(at: rig.agent))
        #expect(rig.archive.list().isEmpty)
    }

    @Test func restoreRefusesWhileAThreadIsActiveAndLeavesBothChatsAlone() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        try rig.put(thread: rig.agent)
        #expect(throws: AgentChatArchiveError.activeSlotOccupied) { try rig.archive.restore(id: rig.id) }
        #expect(rig.isComplete(at: rig.archived))
        #expect(rig.data(rig.agent, "thread.json") == Rig.thread)
    }

    @Test func restoreOfAnUnknownChatThrows() throws {
        let rig = try Rig()
        #expect(throws: AgentChatArchiveError.unknownChat) { try rig.archive.restore(id: UUID()) }
    }

    @Test func restoreClearsOrphanSnapshotsOfNoChat() throws {
        // A first request killed after its snapshot but before its thread was saved leaves snapshots and no thread.
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        try rig.put(snapshots: rig.agent)
        try rig.archive.restore(id: rig.id)
        #expect(rig.isComplete(at: rig.agent))
    }

    @Test func deleteRemovesTheChat() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        try rig.archive.delete(id: rig.id)
        #expect(!FileManager.default.fileExists(atPath: rig.archived.path))
        #expect(rig.archive.list().isEmpty)
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func deleteOfAnUnknownChatIsHarmless() throws {
        let rig = try Rig()
        try rig.archive.delete(id: UUID())
    }

    // MARK: Crash recovery

    enum ArchiveCrash: String, CaseIterable, CustomStringConvertible {
        case metaWrittenOnly, threadMoved, snapshotsMoved, activeMetaRemoved
        var description: String { rawValue }
    }

    @Test("a crash part-way through archive loses no chat", arguments: ArchiveCrash.allCases)
    func archiveCrashIsRecovered(crash: ArchiveCrash) throws {
        let rig = try Rig()
        switch crash {
        case .metaWrittenOnly:
            try rig.putAll(in: rig.agent); try rig.put(meta: rig.tmp)
        case .threadMoved:
            try rig.put(meta: rig.agent); try rig.put(snapshots: rig.agent)
            try rig.put(thread: rig.tmp); try rig.put(meta: rig.tmp)
        case .snapshotsMoved:
            try rig.put(meta: rig.agent)
            try rig.put(thread: rig.tmp); try rig.put(meta: rig.tmp); try rig.put(snapshots: rig.tmp)
        case .activeMetaRemoved:
            try rig.putAll(in: rig.tmp)
        }

        rig.archive.recover()

        #expect(rig.strayWorkFolders.isEmpty)
        if crash == .metaWrittenOnly {
            #expect(rig.threadCopies == (active: true, archived: false), "an archive that never committed leaves the chat active")
            #expect(rig.isComplete(at: rig.agent))
        } else {
            #expect(rig.threadCopies == (active: false, archived: true), "a committed archive finishes")
            #expect(rig.isComplete(at: rig.archived))
            #expect(!rig.exists(rig.agent, "meta.json"))
            #expect(!rig.exists(rig.agent, "snapshots"))
        }
    }

    enum RestoreCrash: String, CaseIterable, CustomStringConvertible {
        case renamed, threadMoved, metaMoved, snapshotsMoved
        var description: String { rawValue }
    }

    @Test("a crash part-way through restore loses no chat", arguments: RestoreCrash.allCases)
    func restoreCrashIsRecovered(crash: RestoreCrash) throws {
        let rig = try Rig()
        let fm = FileManager.default
        try fm.createDirectory(at: rig.restoring, withIntermediateDirectories: true)
        switch crash {
        case .renamed:
            try rig.put(thread: rig.restoring); try rig.put(meta: rig.restoring); try rig.put(snapshots: rig.restoring)
        case .threadMoved:
            try rig.put(thread: rig.agent); try rig.put(meta: rig.restoring); try rig.put(snapshots: rig.restoring)
        case .metaMoved:
            try rig.put(thread: rig.agent); try rig.put(meta: rig.agent); try rig.put(snapshots: rig.restoring)
        case .snapshotsMoved:
            try rig.putAll(in: rig.agent)
        }

        rig.archive.recover()

        #expect(rig.strayWorkFolders.isEmpty)
        #expect(rig.isComplete(at: rig.agent))
        #expect(!fm.fileExists(atPath: rig.archived.path))
    }

    @Test func aRestoringFolderIsPutBackWhenAnotherChatIsActive() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.restoring)
        let otherThread = Data("OTHER-ACTIVE".utf8)
        try otherThread.write(to: rig.agent.appendingPathComponent("thread.json"))

        rig.archive.recover()

        #expect(rig.data(rig.agent, "thread.json") == otherThread)
        #expect(rig.isComplete(at: rig.archived))
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func deleteCrashIsRecovered() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.trash)
        rig.archive.recover()
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func aTempFolderWithoutAThreadIsDeleted() throws {
        let rig = try Rig()
        try rig.put(meta: rig.tmp)
        rig.archive.recover()
        #expect(rig.strayWorkFolders.isEmpty)
    }

    @Test func recoveryNeverRemovesAnActiveThread() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.agent)
        try rig.put(meta: rig.tmp)
        try rig.putAll(in: rig.trash)
        rig.archive.recover()
        #expect(rig.data(rig.agent, "thread.json") == Rig.thread)
    }

    @Test func recoveryIsIdempotent() throws {
        let rig = try Rig()
        try rig.put(thread: rig.tmp); try rig.put(meta: rig.tmp); try rig.put(snapshots: rig.agent)
        rig.archive.recover()
        rig.archive.recover()
        #expect(rig.isComplete(at: rig.archived))
    }

    @Test func everyOperationRecoversFirst() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.tmp) // a committed archive that crashed before its final rename
        #expect(rig.archive.list().map(\.id) == [rig.id])
        #expect(rig.strayWorkFolders.isEmpty)
    }

    // MARK: Listing and titles

    @Test func listIsNewestFirstAndReadsOnlyMeta() throws {
        let rig = try Rig()
        let older = AgentChatMeta(id: UUID(), title: "Older", titleSource: .prompt, createdAt: Date(timeIntervalSince1970: 1),
                                  updatedAt: Date(timeIntervalSince1970: 50), requestCount: 1)
        let newer = AgentChatMeta(id: UUID(), title: "Newer", titleSource: .model, createdAt: Date(timeIntervalSince1970: 1),
                                  updatedAt: Date(timeIntervalSince1970: 500), requestCount: 4)
        for meta in [older, newer] {
            let dir = rig.history.appendingPathComponent(meta.id.uuidString)
            try rig.put(thread: dir)
            try meta.write(to: dir.appendingPathComponent("meta.json"))
        }
        #expect(rig.archive.list().map(\.title) == ["Newer", "Older"])
    }

    @Test func listRepairsAMissingMetaFromTheThread() throws {
        let rig = try Rig()
        try FileManager.default.createDirectory(at: rig.archived, withIntermediateDirectories: true)
        try AgentThreadCodec.encode(thread(requests: 3)).write(to: rig.archived.appendingPathComponent("thread.json"))

        let listed = rig.archive.list()
        #expect(listed.count == 1)
        #expect(listed.first?.id == rig.id)
        #expect(listed.first?.requestCount == 3)
        #expect(AgentChatMeta.read(rig.archived.appendingPathComponent("meta.json"))?.requestCount == 3, "the repair is written back")
    }

    @Test func listStillShowsAChatWhoseThreadCannotBeRead() throws {
        let rig = try Rig()
        try rig.put(thread: rig.archived) // not a valid thread
        #expect(rig.archive.list().map(\.id) == [rig.id])
    }

    @Test func listIgnoresFoldersThatAreNotChats() throws {
        let rig = try Rig()
        try FileManager.default.createDirectory(at: rig.history.appendingPathComponent("not-a-uuid"), withIntermediateDirectories: true)
        #expect(rig.archive.list().isEmpty)
    }

    @Test func listTrustsTheFolderNameOverAMismatchedMetaID() throws {
        let rig = try Rig()
        try rig.put(thread: rig.archived)
        var meta = rig.meta(); meta.id = UUID()
        try meta.write(to: rig.archived.appendingPathComponent("meta.json"))
        #expect(rig.archive.list().map(\.id) == [rig.id])
    }

    @Test func setTitleUpdatesAnArchivedChat() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        #expect(try rig.archive.setTitle(id: rig.id, title: "Renamed", source: .model))
        #expect(rig.archive.list().first?.title == "Renamed")
        #expect(rig.archive.list().first?.titleSource == .model)
    }

    @Test func setTitleUpdatesTheActiveChatFirst() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.agent)
        #expect(try rig.archive.setTitle(id: rig.id, title: "Active Name", source: .model))
        #expect(rig.archive.activeMeta()?.title == "Active Name")
    }

    @Test func aGeneratedTitleNeverOverwritesAUserTitle() throws {
        let rig = try Rig()
        try rig.putAll(in: rig.archived)
        _ = try rig.archive.setTitle(id: rig.id, title: "Mine", source: .user)
        #expect(try rig.archive.setTitle(id: rig.id, title: "Generated", source: .model) == false)
        #expect(try rig.archive.setTitle(id: rig.id, title: "Generated", source: .prompt) == false)
        #expect(rig.archive.list().first?.title == "Mine")
        #expect(try rig.archive.setTitle(id: rig.id, title: "Mine Again", source: .user))
        #expect(rig.archive.list().first?.title == "Mine Again")
    }

    @Test func setTitleForAnUnknownChatChangesNothing() throws {
        let rig = try Rig()
        #expect(try rig.archive.setTitle(id: UUID(), title: "X", source: .model) == false)
    }
}
