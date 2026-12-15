import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private struct FakeBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private final class Spy<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

/// A prefix the test can swap between chats.
private final class PrefixBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AgentPrefix
    init(_ value: AgentPrefix) { self.value = value }
    var current: AgentPrefix { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ file: String, _ body: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"\#(file)","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

private func edit(_ n: Int, file: String = "ContentView.swift") -> [ScriptedBackend.Step] {
    [tools(write("w\(n)", file, "// v\(n)")), tools(call("b\(n)", "build", "{}")), done]
}

private let opus = "claude-opus-5-5"
private let haiku = "claude-haiku-5-5"

private struct Fixture {
    let store: ProjectStore
    let project: Project
    let backend: ScriptedBackend
    let models: Spy<String>
    let prefix: PrefixBox
    var agent: URL { store.directory(project.id).appendingPathComponent("agent") }
    var archive: AgentChatArchive { AgentChatArchive(store: store, projectID: project.id) }
    func contents(_ file: String = "ContentView.swift") throws -> String { try store.read(file: file, in: project.id) }
}

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], store existing: (ProjectStore, Project)? = nil,
                      prefix: PrefixBox? = nil) throws -> (AgentChat, Fixture) {
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatHistory-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let box = prefix ?? PrefixBox(AgentPrefix(system: "system A", tools: []))
    let backend = ScriptedBackend(steps)
    let models = Spy<String>()
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { model in models.add(model.id); return backend },
                         clock: { Date(timeIntervalSince1970: 5_000) }, prefix: { box.current })
    return (chat, Fixture(store: store, project: project, backend: backend, models: models, prefix: box))
}

// MARK: Tests

@MainActor @Suite struct AgentChatHistoryTests {
    @Test func newChatArchivesTheChatWithItsTitleSlotAndSnapshots() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        try await chat.send("first", model: opus)
        try await chat.send("second", model: opus)
        let id = try #require(chat.activeMeta?.id)

        try chat.newChat(model: haiku)

        let archived = fx.archive.list()
        #expect(archived.map(\.id) == [id])
        #expect(archived.first?.requestCount == 2)
        #expect(!FileManager.default.fileExists(atPath: AgentChat.threadURL(store: fx.store, projectID: fx.project.id).path))
        #expect(chat.activeMeta == nil)
        #expect(chat.thread == AgentThread.new(model: haiku))
        #expect(!chat.canUndo)
        #expect(FileManager.default.fileExists(atPath: fx.agent.appendingPathComponent("history/\(id.uuidString)/snapshots").path))
    }

    @Test func aChatWithNoRequestsIsNotArchived() async throws {
        let (chat, fx) = try makeChat([])
        try chat.newChat(model: opus)
        try chat.newChat(model: opus)
        #expect(fx.archive.list().isEmpty)
    }

    @Test func aFailedArchiveKeepsTheChatActiveAndThrows() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("a", model: opus)
        let before = try Data(contentsOf: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        // A file where the history folder must go makes the archive impossible.
        try Data().write(to: fx.agent.appendingPathComponent("history"))

        #expect(throws: (any Error).self) { try chat.newChat(model: haiku) }
        #expect(chat.thread?.requests.count == 1, "the chat is still there")
        #expect(try Data(contentsOf: AgentChat.threadURL(store: fx.store, projectID: fx.project.id)) == before)
    }

    @Test func reopenSwapsTheActiveAndArchivedChats() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2, file: "Other.swift") + edit(3))
        try await chat.send("chat A request", model: opus)
        let a = try #require(chat.activeMeta?.id)
        let aThread = try #require(chat.thread)
        try chat.newChat(model: opus)
        try await chat.send("chat B request", model: opus)
        let b = try #require(chat.activeMeta?.id)
        #expect(a != b)

        try chat.reopen(id: a)

        #expect(chat.activeMeta?.id == a)
        #expect(chat.thread == aThread)
        #expect(chat.canUndo, "A's snapshot came back with it")
        #expect(fx.archive.list().map(\.id) == [b])
        #expect(chat.currentRunner == nil)
    }

    @Test func undoAfterReopenRestoresTheReopenedChatsFiles() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        let original = try fx.contents()
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: opus)
        try await chat.send("B", model: opus)
        #expect(try fx.contents() == "// v2")

        try chat.reopen(id: a)
        #expect(try chat.undo())
        #expect(try fx.contents() == original, "A's pre-request snapshot, not B's")
    }

    @Test func reopenOfAChatThenOfTheOtherRoundTripsBothWithoutLoss() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        let aBytes = try Data(contentsOf: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        try chat.newChat(model: opus)
        try await chat.send("B", model: opus)
        let b = try #require(chat.activeMeta?.id)

        try chat.reopen(id: a)
        try chat.reopen(id: b)
        try chat.reopen(id: a)

        #expect(try Data(contentsOf: AgentChat.threadURL(store: fx.store, projectID: fx.project.id)) == aBytes)
        #expect(Set(fx.archive.list().map(\.id)) == [b])
    }

    @Test func reopenIsRefusedWhileARequestRuns() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2) + [.hang])
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: opus)
        try await chat.send("B", model: opus)
        let task = Task { try await chat.send("running", model: opus) }
        while !chat.isRunning || fx.backend.requests.count < 7 { await Task.yield() }

        #expect(throws: AgentChatError.busy) { try chat.reopen(id: a) }
        #expect(fx.archive.list().map(\.id) == [a], "nothing moved")

        chat.cancel()
        _ = try await task.value
    }

    @Test func reopenOfAnUnknownChatChangesNothing() async throws {
        let (chat, _) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let before = chat.thread
        #expect(throws: AgentChatArchiveError.unknownChat) { try chat.reopen(id: UUID()) }
        #expect(chat.thread == before)
    }

    @Test func reopeningTheActiveChatIsANoOp() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let id = try #require(chat.activeMeta?.id)
        try chat.reopen(id: id)
        #expect(chat.thread?.requests.count == 1)
        #expect(fx.archive.list().isEmpty)
    }

    @Test func reopenDiscardsAnEmptyActiveChatInsteadOfArchivingIt() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: opus) // empty active chat now
        try chat.reopen(id: a)
        #expect(fx.archive.list().isEmpty)
        #expect(chat.thread?.requests.count == 1)
    }

    @Test func deleteArchivedRemovesTheChat() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: opus)
        try chat.deleteArchived(id: a)
        #expect(fx.archive.list().isEmpty)
        #expect(throws: AgentChatArchiveError.unknownChat) { try chat.reopen(id: a) }
    }

    @Test func aLegacyThreadWithNoMetaLoadsUnchangedAndGetsAnIDOnItsFirstMetaWrite() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let thread = try #require(chat.thread)
        try FileManager.default.removeItem(at: fx.agent.appendingPathComponent("meta.json"))

        let (fresh, _) = try makeChat([], store: (fx.store, fx.project))
        try fresh.load()
        #expect(fresh.thread == thread)
        #expect(fresh.activeMeta == nil)
        let meta = try #require(fresh.ensureMeta())
        #expect(meta.requestCount == 1)
        #expect(fresh.activeMeta == meta)
        #expect(AgentChatMeta.read(fx.agent.appendingPathComponent("meta.json")) == meta)
    }

    @Test func eachFinishedRequestRefreshesTheActiveMetaAndKeepsItsTitle() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        try await chat.send("A", model: opus)
        let first = try #require(chat.activeMeta)
        #expect(first.requestCount == 1)
        try chat.setTitle(chatID: first.id, title: "Counter App", source: .model)

        try await chat.send("more", model: opus)
        let second = try #require(chat.activeMeta)
        #expect(second.id == first.id)
        #expect(second.requestCount == 2)
        #expect(second.title == "Counter App")
        #expect(AgentChatMeta.read(fx.agent.appendingPathComponent("meta.json")) == second)
    }

    @Test func afterReopenTheNextSendUsesTheReopenedChatsModelAndPrefix() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2) + edit(3))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: haiku)
        fx.prefix.current = AgentPrefix(system: "system B", tools: [])
        try await chat.send("B", model: haiku)
        #expect(chat.thread?.prefix?.system == "system B")

        try chat.reopen(id: a)
        fx.prefix.current = AgentPrefix(system: "system C (a newer app)", tools: [])
        try await chat.send("A again", model: haiku)

        #expect(fx.models.all.last == opus, "A's model, whatever the caller passes now")
        #expect(fx.backend.requests.last?.system == "system A")
        #expect(chat.thread?.requests.count == 2)
    }

    @Test func renameSetsAUserTitleThatAGeneratedOneCannotReplace() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let id = try #require(chat.activeMeta?.id)
        try chat.rename(id: id, title: "  My Chat  ")
        #expect(chat.activeMeta?.title == "My Chat")
        try chat.setTitle(chatID: id, title: "Generated", source: .model)
        #expect(chat.activeMeta?.title == "My Chat")

        try chat.newChat(model: opus)
        try chat.rename(id: id, title: "Archived Name")
        #expect(fx.archive.list().first?.title == "Archived Name")
    }

    @Test func aBlankRenameIsIgnored() async throws {
        let (chat, _) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let id = try #require(chat.activeMeta?.id)
        try chat.setTitle(chatID: id, title: "Keep", source: .prompt)
        try chat.rename(id: id, title: "   ")
        #expect(chat.activeMeta?.title == "Keep")
    }

    @Test func aCorruptActiveThreadIsArchivedByNewChatNotDestroyed() async throws {
        let (chat, fx) = try makeChat(edit(1))
        let url = AgentChat.threadURL(store: fx.store, projectID: fx.project.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        try chat.newChat(model: opus)
        #expect(fx.archive.list().count == 1)
        try await chat.send("go", model: opus)
        #expect(chat.thread?.requests.count == 1)
    }

    @Test func aChatReloadedMidAskIsSettledBeforeItIsArchived() async throws {
        let ask = call("a1", "ask_user", #"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false}]}"#)
        let (chat, fx) = try makeChat(edit(1) + [tools(ask), done])
        try await chat.send("first", model: opus)
        let sending = Task { try await chat.send("second", model: opus) }
        while chat.pendingAsk == nil { await Task.yield() }
        let url = AgentChat.threadURL(store: fx.store, projectID: fx.project.id)
        let saved = try Data(contentsOf: url)
        chat.cancel()
        _ = try await sending.value
        try saved.write(to: url) // the app was killed while asking

        let (relaunched, _) = try makeChat([], store: (fx.store, fx.project))
        try relaunched.load()
        #expect(relaunched.pendingAsk != nil)
        try relaunched.newChat(model: opus)

        let archivedID = try #require(fx.archive.list().first?.id)
        let archivedThread = fx.agent.appendingPathComponent("history/\(archivedID.uuidString)/thread.json")
        let decoded = try AgentThreadCodec.decode(Data(contentsOf: archivedThread))
        #expect(decoded.pendingRequest == nil, "an archived chat never resumes against files another chat changed")
        #expect(relaunched.pendingAsk == nil)
    }

    // MARK: Interrupted chats (messages and a snapshot, but no request summary)

    private static let composedPrompt = "Files changed by the user since your last turn: App.swift\n\nMake it blue and add a counter\n\nThe project currently contains these files:\n- App.swift"

    /// What a first request killed mid-run leaves: the user message, an assistant tool call nobody answered, snapshot 0,
    /// no request summary and no pending request.
    private func writeInterruptedChat(_ fx: Fixture) throws {
        var thread = AgentThread.new(model: opus)
        thread.messages = [
            AgentMessage(role: .user, content: [.text(Self.composedPrompt)]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: "write_file", input: nil, rawInput: "{}")]),
        ]
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        try AgentSnapshotStore(store: fx.store, projectID: fx.project.id).take(n: 0)
    }

    @Test func newChatArchivesAnInterruptedFirstRequestInsteadOfDeletingIt() async throws {
        let (chat, fx) = try makeChat([])
        try writeInterruptedChat(fx)
        let (relaunched, _) = try makeChat([], store: (fx.store, fx.project))

        try relaunched.newChat(model: opus)

        let listed = try #require(fx.archive.list().first)
        #expect(fx.archive.list().count == 1)
        #expect(listed.requestCount == 0)
        #expect(listed.title == "Make it blue and add a counter", "from the user's prompt, not the file-change note")
        #expect(listed.titleSource == .prompt)
        let folder = fx.agent.appendingPathComponent("history/\(listed.id.uuidString)")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("snapshots/0").path), "its undo snapshot is kept")
        _ = chat
    }

    @Test func reopenArchivesAnInterruptedActiveChatToo() async throws {
        let (chat, fx) = try makeChat(edit(1))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.newChat(model: opus)
        try writeInterruptedChat(fx)
        let (relaunched, _) = try makeChat([], store: (fx.store, fx.project))

        try relaunched.reopen(id: a)

        #expect(relaunched.chatID == a)
        let interrupted = try #require(fx.archive.list().first)
        #expect(interrupted.requestCount == 0)
        #expect(interrupted.title == "Make it blue and add a counter")
        // It reopens as interrupted, ; Undo waits until the request is continued or given up.
        try relaunched.reopen(id: interrupted.id)
        #expect(relaunched.interrupted != nil)
        #expect(!relaunched.canUndo)
    }

    @Test func aChatWithNeitherMessagesNorSnapshotsIsStillDiscarded() async throws {
        let (chat, fx) = try makeChat([])
        try AgentChat.write(AgentThread.new(model: opus), to: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        try chat.newChat(model: opus)
        #expect(fx.archive.list().isEmpty)
    }

    // MARK: Project-level checkpoints outlive every chat operation

    /// New chat, then reopen an old chat, then new chat again: the checkpoint is listed and restorable throughout.
    private func assertSurvivesChatChanges(_ chat: AgentChat, fx: Fixture, checkpoint: Checkpoint, firstChat a: UUID,
                                           restoresTo expected: String) async throws {
        func listed() -> Bool { chat.checkpoints().contains { $0.id == checkpoint.id && $0.meta.kind == checkpoint.meta.kind } }
        try chat.newChat(model: opus)
        #expect(listed(), "survives New Chat")
        try chat.reopen(id: a)
        #expect(listed(), "survives opening an old chat")
        try chat.newChat(model: opus)
        #expect(listed(), "survives New Chat again")
        #expect(try chat.restoreCheckpoint(id: checkpoint.id))
        #expect(try fx.contents() == expected, "and still restores")
    }

    @Test func aManualCheckpointSurvivesNewChatAndReopeningAnOldChat() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        let manual = try chat.saveCheckpoint(name: "mine")
        try await chat.send("A2", model: opus)
        #expect(try fx.contents() == "// v2")
        try await assertSurvivesChatChanges(chat, fx: fx, checkpoint: manual, firstChat: a, restoresTo: "// v1")
    }

    @Test func aBeforeRestoreCheckpointSurvivesNewChatAndReopeningAnOldChat() async throws {
        let (chat, fx) = try makeChat(edit(1) + edit(2))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        let manual = try chat.saveCheckpoint(name: "mine")
        try await chat.send("A2", model: opus)
        #expect(try chat.restoreCheckpoint(id: manual.id))
        let before = try #require(chat.checkpoints().first { $0.meta.kind == .beforeRestore })
        try await assertSurvivesChatChanges(chat, fx: fx, checkpoint: before, firstChat: a, restoresTo: "// v2")
    }

    @Test func agentCheckpointsStayWithTheirChat() async throws {
        let (chat, _) = try makeChat(edit(1) + edit(2))
        try await chat.send("A", model: opus)
        let a = try #require(chat.activeMeta?.id)
        try chat.saveCheckpoint(name: "mine")
        try chat.newChat(model: opus)
        #expect(chat.checkpoints().map(\.meta.kind) == [.manual], "the old chat's agent checkpoint left with it")
        try await chat.send("B", model: opus)
        #expect(Set(chat.checkpoints().map(\.id)).count == 2)
        try chat.reopen(id: a)
        #expect(chat.checkpoints().filter { $0.meta.kind == .agent }.map(\.meta.label) == ["A"])
        #expect(chat.checkpoints().filter { $0.meta.kind == .manual }.count == 1)
    }
}

