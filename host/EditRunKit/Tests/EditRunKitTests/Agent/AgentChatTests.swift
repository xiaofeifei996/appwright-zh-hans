import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private final class Spy<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ file: String, _ body: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"\#(file)","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func turn(_ stop: StopReason, _ content: [ContentBlock], usage: TokenUsage = TokenUsage()) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: usage, servedModel: "claude-opus-5-5"))
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step { turn(.toolUse, blocks) }
private let done: ScriptedBackend.Step = turn(.endTurn, [.text("Done.")])
private let listFiles = call("l", "list_files", "{}")

/// One request that writes `file`, builds, and finishes.
private func editRequest(_ n: Int, file: String = "ContentView.swift", body: String? = nil,
                         usage: TokenUsage = TokenUsage()) -> [ScriptedBackend.Step] {
    [tools(write("w\(n)", file, body ?? "// v\(n)")), turn(.toolUse, [call("b\(n)", "build", "{}")], usage: usage), done]
}

private func isValidThread(_ messages: [AgentMessage]) -> Bool {
    for (i, message) in messages.enumerated() {
        guard message.role == (i % 2 == 0 ? .user : .assistant) else { return false }
        let useIDs = message.content.compactMap { block -> String? in
            if case .toolUse(let id, _, _, _) = block { id } else { nil }
        }
        guard message.role == .assistant, !useIDs.isEmpty else { continue }
        guard i + 1 < messages.count else { return false }
        let answered = messages[i + 1].content.compactMap { block -> String? in
            if case .toolResult(let id, _, _, _, _) = block { id } else { nil }
        }
        if answered != useIDs { return false }
    }
    return true
}

private func text(of message: AgentMessage) -> String {
    message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
}

private let t0 = Date(timeIntervalSince1970: 5_000)

private struct Fixture {
    let store: ProjectStore
    let project: Project
    let backend: ScriptedBackend
    let models: Spy<String>
    let persisted: Spy<AgentThread>
}

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], caps: AgentRunner.Caps = .init(), store existing: (ProjectStore, Project)? = nil,
                      wrap: (ScriptedBackend) -> any AgentBackend = { $0 }, failPersistCall: Int? = nil,
                      prepare: (@MainActor () throws -> Void)? = nil)
    throws -> (AgentChat, Fixture) {
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let backend = ScriptedBackend(steps)
    let models = Spy<String>(), persisted = Spy<AgentThread>()
    let url = store.directory(project.id).appendingPathComponent("agent/thread.json")
    let wrapped = wrap(backend)
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { model in models.add(model.id); return wrapped },
                         clock: { t0 }, caps: caps, prepare: prepare,
                         persist: { thread in
                             persisted.add(thread)
                             if persisted.all.count == failPersistCall { throw CocoaError(.fileWriteNoPermission) }
                             try AgentChat.write(thread, to: url)
                         })
    return (chat, Fixture(store: store, project: project, backend: backend, models: models, persisted: persisted))
}

private let opus = "claude-opus-5-5"
private let haiku = "claude-haiku-5-5"

// MARK: Tests

@MainActor @Suite struct AgentChatTests {
    @Test func aRequestPersistsTheThreadAndAFreshChatLoadsItBack() async throws {
        let (chat, fx) = try makeChat(editRequest(1))
        let summary = try await chat.send("make a counter", model: opus)
        #expect(summary.outcome == "succeeded")
        let thread = try #require(chat.thread)
        #expect(thread.model == opus)
        #expect(thread.requests.count == 1 && thread.requests[0].prompt == "make a counter")
        #expect(isValidThread(thread.messages))

        let (reopened, _) = try makeChat([], store: (fx.store, fx.project))
        try reopened.load()
        #expect(reopened.thread == thread)
    }

    @Test func aFollowUpSendsTheFullPriorThreadThenTheNewMessage() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("first", model: opus)
        let afterOne = try #require(chat.thread).messages
        try await chat.send("second", model: opus)
        let firstOfSecond = try #require(fx.backend.requests[3].messages)
        // The prior thread as the API gets it: the first request compacted, nothing dropped.
        #expect(Array(firstOfSecond.prefix(afterOne.count)) == APIHistory.compact(afterOne, requestStart: afterOne.count))
        #expect(firstOfSecond.count == afterOne.count + 1)
        let last = try #require(firstOfSecond.last)
        #expect(last.role == .user && text(of: last).contains("second"))
        #expect(try #require(chat.thread).requests.map(\.firstMessageIndex) == [0, afterOne.count])
    }

    @Test func fileEditsMadeByTheUserBetweenRequestsArePrefixed() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("first", model: opus)
        try fx.store.write(file: "App.swift", contents: "// handmade", in: fx.project.id)
        try await chat.send("second", model: opus)
        let message = try #require(fx.backend.requests[3].messages.last)
        #expect(text(of: message).hasPrefix("Files changed by the user since your last turn: App.swift\n\nsecond"))
    }

    @Test func noPrefixWhenTheUserChangedNothing() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("first", model: opus)
        try await chat.send("second", model: opus)
        let message = try #require(fx.backend.requests[3].messages.last)
        #expect(!text(of: message).contains("Files changed by the user"))
        #expect(try #require(fx.backend.requests.first?.messages.first.map(text)).contains("first"))
        #expect(!text(of: try #require(fx.backend.requests.first?.messages.first)).contains("Files changed"))
    }

    @Test func undoRestoresFilesAndOrderToBeforeTheLastRequest() async throws {
        let (chat, fx) = try makeChat([tools(write("w", "Extra.swift", "extra"), write("x", "ContentView.swift", "// new")),
                                       tools(call("b", "build", "{}")), done])
        let before = try fx.store.load(fx.project.id).fileOrder
        let beforeView = try fx.store.read(file: "ContentView.swift", in: fx.project.id)
        try await chat.send("go", model: opus)
        #expect(chat.canUndo)
        #expect(try fx.store.load(fx.project.id).fileOrder == before + ["Extra.swift"])

        #expect(try chat.undo())
        #expect(try fx.store.load(fx.project.id).fileOrder == before)
        #expect(try fx.store.read(file: "ContentView.swift", in: fx.project.id) == beforeView)
        #expect(!chat.canUndo)
    }

    @Test func undoAppendsTheNoteKeepsRolesAlternatingAndResetsTheBaseline() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("first", model: opus)
        try chat.undo()
        let thread = try #require(chat.thread)
        let last = try #require(thread.messages.last)
        #expect(last.role == .user)
        #expect(text(of: last) == AgentChat.undoNote)
        #expect(isValidThread(thread.messages))
        #expect(fx.persisted.all.last == thread)

        try await chat.send("second", model: opus)
        let sent = try #require(fx.backend.requests[3].messages.last)
        #expect(text(of: sent).hasPrefix(AgentChat.undoNote + "\nsecond"))
        #expect(!text(of: sent).contains("Files changed by the user"))
    }

    @Test func undoWithNothingToUndoThrows() async throws {
        let (chat, _) = try makeChat([])
        #expect(throws: AgentSnapshotError.nothingToUndo) { try chat.undo() }
    }

    @Test func onlyTheLastThirtyAgentCheckpointsAreKeptAndThirtyUndosWork() async throws {
        let total = AgentSnapshotStore.agentKept + 2
        let steps = (1...total).flatMap { editRequest($0) }
        let (chat, fx) = try makeChat(steps)
        for n in 1...total { try await chat.send("r\(n)", model: opus) }
        let snapshots = AgentSnapshotStore(store: fx.store, projectID: fx.project.id)
        #expect(snapshots.available().count == AgentSnapshotStore.agentKept)
        for _ in 0..<AgentSnapshotStore.agentKept { #expect(try chat.undo()) }
        // The two oldest requests lost their checkpoints, so the last undo lands after request 2.
        #expect(try fx.store.read(file: "ContentView.swift", in: fx.project.id) == "// v2")
        #expect(throws: AgentSnapshotError.nothingToUndo) { try chat.undo() }
    }

    @Test func theThreadKeepsItsModelWhateverLaterRequestsPass() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("a", model: opus)
        try await chat.send("b", model: haiku)
        #expect(fx.models.all == [opus, opus])
        #expect(chat.thread?.model == opus)
    }

    @Test func newChatClearsTheThreadAndSnapshotsAndTakesTheNewModel() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("a", model: opus)
        try chat.newChat(model: haiku)
        #expect(chat.thread?.messages.isEmpty == true && chat.thread?.model == haiku)
        #expect(chat.currentRunner == nil, "the old request's log must not linger in the new chat")
        #expect(!chat.canUndo)
        let threadURL = fx.store.directory(fx.project.id).appendingPathComponent("agent/thread.json")
        #expect(!FileManager.default.fileExists(atPath: threadURL.path))
        try await chat.send("b", model: opus)
        #expect(fx.models.all == [opus, haiku])
        let first = try #require(fx.backend.requests[3].messages)
        #expect(first.count == 1)
    }

    @Test func capsApplyPerRequestNotPerThread() async throws {
        let spin = tools(listFiles)
        let (chat, fx) = try makeChat([spin, spin, spin, spin, spin, spin], caps: .init(maxTurns: 2))
        let one = try await chat.send("a", model: opus)
        let two = try await chat.send("b", model: opus)
        #expect(one.outcome == "turn_limit" && two.outcome == "turn_limit")
        #expect(fx.backend.requests.count == 4)
        let thread = try #require(chat.thread)
        #expect(isValidThread(thread.messages))
        // A turn-limit stop ends on a user message, so request 2's text joined it rather than starting a new one.
        #expect(thread.messages[4].content.count == 2)
        #expect(thread.messages.last?.role == .user)
    }

    @Test func everyPersistedThreadIsValidSoACrashBetweenCheckpointsLosesNothingUsable() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + [tools(write("w", "ContentView.swift", "x"), listFiles), .hang])
        try await chat.send("a", model: opus)
        let task = Task { try await chat.send("b", model: opus) }
        while fx.backend.requests.count < 5 { await Task.yield() }
        // The app dies here: only what was persisted so far survives.
        let survivor = try #require(fx.persisted.all.last)
        #expect(fx.persisted.all.allSatisfy { isValidThread($0.messages) })
        #expect(survivor.messages.last?.role == .user)
        let answeredIDs = survivor.messages.flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(let id, _, _, _, _) = block { id } else { nil }
        }
        #expect(answeredIDs.contains("w") && answeredIDs.contains("l"), "request 2's write round must be on disk")
        task.cancel()
        _ = try await task.value
    }

    @Test func undoAndNewChatAreRefusedWhileARequestRuns() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + [.hang])
        try await chat.send("a", model: opus)
        let before = try fx.store.read(file: "ContentView.swift", in: fx.project.id)
        let task = Task { try await chat.send("b", model: opus) }
        while !chat.isRunning || fx.backend.requests.count < 4 { await Task.yield() }
        #expect(!chat.canUndo)
        #expect(try chat.undo() == false)
        #expect(throws: AgentChatError.busy) { try chat.newChat(model: haiku) }
        #expect(try fx.store.read(file: "ContentView.swift", in: fx.project.id) == before)
        chat.cancel()
        let summary = try await task.value
        #expect(summary.outcome == "cancelled")
        #expect(!chat.isRunning && chat.canUndo)
    }

    @Test func aSecondSendWhileRunningThrowsBusy() async throws {
        let (chat, fx) = try makeChat([.hang])
        let task = Task { try await chat.send("a", model: opus) }
        while !chat.isRunning || fx.backend.requests.isEmpty { await Task.yield() }
        await #expect(throws: AgentChatError.busy) { try await chat.send("b", model: opus) }
        chat.cancel()
        _ = try await task.value
    }

    @Test func theSummaryRecordsOutcomeFilesCostAndContextSize() async throws {
        let usage = TokenUsage(input: 10, output: 20, cacheRead: 100, cacheWrite: 5)
        let (chat, _) = try makeChat(editRequest(1, usage: usage))
        let summary = try await chat.send("go", model: opus)
        #expect(summary.index == 0 && summary.outcome == "succeeded")
        #expect(summary.filesChanged == ["ContentView.swift"])
        #expect(summary.startedAt == t0 && summary.wallTimeSeconds == 0)
        #expect(summary.costUSD != nil)
        #expect(summary.usage.cacheRead == 100)
        // Context size is the last turn's input side, not a running total.
        #expect(chat.thread?.contextTokens == 0, "the last turn had no usage")
        #expect(summary.log.contains { if case .build(let ok, _, _) = $0.kind { ok } else { false } })
    }

    @Test func contextTokensAreTheLatestTurnsInputPlusCache() async throws {
        let usage = TokenUsage(input: 10, output: 20, cacheRead: 100, cacheWrite: 5)
        let steps = [tools(write("w", "ContentView.swift", "x")), turn(.toolUse, [call("b", "build", "{}")]),
                     turn(.endTurn, [.text("ok")], usage: usage)]
        let (chat, _) = try makeChat(steps)
        try await chat.send("go", model: opus)
        #expect(chat.thread?.contextTokens == 115)
    }

    @Test func aThreadWhoseSnapshotCounterCannotAdvanceThrowsInsteadOfTrapping() async throws {
        let (chat, fx) = try makeChat(editRequest(1))
        try AgentChat.write(AgentThread(model: opus, nextSnapshot: Int.max),
                            to: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        await #expect(throws: AgentChatError.snapshotCounterExhausted) { try await chat.send("go", model: opus) }
        #expect(fx.backend.requests.isEmpty)
        #expect(!chat.canUndo)
    }

    @Test func aFailedPersistAfterTheSnapshotRemovesThatSnapshot() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2), failPersistCall: nil)
        try await chat.send("a", model: opus)
        let snapshots = AgentSnapshotStore(store: fx.store, projectID: fx.project.id)
        let kept = snapshots.available()
        let (failing, fx2) = try makeChat(editRequest(2), store: (fx.store, fx.project), failPersistCall: 1)
        try failing.load()
        await #expect(throws: CocoaError.self) { try await failing.send("b", model: opus) }
        #expect(snapshots.available() == kept)
        #expect(fx2.backend.requests.isEmpty)
        #expect(failing.canUndo == !kept.isEmpty)
        #expect(chat.thread?.nextSnapshot == failing.thread?.nextSnapshot, "the failed request must not advance the counter")
    }

    @Test func aFailedFirstPersistLeavesNothingToUndo() async throws {
        let (chat, fx) = try makeChat(editRequest(1), failPersistCall: 1)
        await #expect(throws: CocoaError.self) { try await chat.send("a", model: opus) }
        #expect(AgentSnapshotStore(store: fx.store, projectID: fx.project.id).available().isEmpty)
        #expect(!chat.canUndo)
    }

    @Test func theBaselineIsKeptWhenTheFilesCantBeHashedAfterARequest() async throws {
        final class Sabotage: AgentBackend, @unchecked Sendable {
            let inner: ScriptedBackend, onCall: (Int) -> Void
            init(_ inner: ScriptedBackend, onCall: @escaping (Int) -> Void) { self.inner = inner; self.onCall = onCall }
            func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                      onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
                onCall(inner.requests.count + 1)
                return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
            }
        }
        var view: URL!
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2), wrap: { backend in
            Sabotage(backend) { call in
                // Request 2's last turn: make a project file unreadable so the end-of-request hash fails.
                if call == 6 { try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: view.path) }
            }
        })
        view = fx.store.directory(fx.project.id).appendingPathComponent("ContentView.swift")
        try await chat.send("a", model: opus)
        let baseline = try #require(chat.thread?.baselineHashes)
        try await chat.send("b", model: opus)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: view.path)
        #expect(chat.thread?.baselineHashes == baseline)
        #expect(chat.thread?.requests.count == 2)
    }

    @Test func newChatOfAnEmptyChatResetsInMemoryStateEvenWhenClearingThrowsAndStillRemovesTheThread() async throws {
        // A chat with no requests, messages or snapshots is discarded, not archived: the in-memory chat resets even if
        // removing the file fails. (A read-only agent folder makes the removal fail.)
        let (chat, fx) = try makeChat([])
        let agent = fx.store.directory(fx.project.id).appendingPathComponent("agent")
        let threadURL = AgentChat.threadURL(store: fx.store, projectID: fx.project.id)
        try AgentChat.write(AgentThread.new(model: opus), to: threadURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: agent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path) }
        #expect(throws: (any Error).self) { try chat.newChat(model: haiku) }
        #expect(chat.thread == AgentThread.new(model: haiku))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path)
    }

    @Test func aRunnerThatNeverStartedDoesNotOverwriteTheThreadsHistory() async throws {
        let (chat, fx) = try makeChat(editRequest(1))
        try await chat.send("a", model: opus)
        let before = try #require(chat.thread).messages
        let runner = AgentRunner(backend: fx.backend,
                                 executor: ProjectToolExecutor(store: fx.store, projectID: fx.project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true }),
                                 model: .opus)
        await runner.run(messages: [], prompt: "x")
        _ = try chat.finishRequest(of: runner, prompt: "x", firstMessageIndex: 0, startedAt: t0)
        #expect(chat.thread?.messages == before)
        #expect(fx.persisted.all.last?.messages == before)
    }

    @Test func aKeyHeldByTheBackendNeverReachesTheThreadFileTheSummaryOrTheRecord() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatKey-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let transport = FakeTransport([FakeTransport.status(400, body: "bad x-api-key \(sentinelKey)")])
        let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                             backend: { _ in ClaudeBackend(apiKey: sentinelKey, model: .opus, transport: transport) },
                             clock: { t0 })
        let summary = try await chat.send("go", model: opus)
        #expect(summary.outcome == "api_error")
        let file = try Data(contentsOf: AgentChat.threadURL(store: store, projectID: project.id))
        let record = try #require(chat.currentRunner).makeRecord(threadRequest: summary.index).encoded()
        for bytes in [file, record, Data(String(describing: summary).utf8)] {
            #expect(!String(decoding: bytes, as: UTF8.self).contains(sentinelKey))
        }
        #expect(summary.outcomeDetail?.isEmpty == false)
    }

    @Test func theNewChatBannerIsSuggestedAboveTheContextThreshold() throws {
        let (chat, fx) = try makeChat([])
        let url = AgentChat.threadURL(store: fx.store, projectID: fx.project.id)
        try AgentChat.write(AgentThread(model: opus, contextTokens: AgentChat.newChatSuggestedAboveTokens), to: url)
        try chat.load()
        #expect(!chat.suggestsNewChat)
        try AgentChat.write(AgentThread(model: opus, contextTokens: AgentChat.newChatSuggestedAboveTokens + 1), to: url)
        let (fresh, _) = try makeChat([], store: (fx.store, fx.project))
        try fresh.load()
        #expect(fresh.suggestsNewChat)
    }

    @Test(arguments: ["context_full", "new_chat_needed"])
    func theBannerStaysHiddenWhileTheLastRequestsCardOffersNewChat(outcome: String) throws {
        // The card already offers New Chat; a second button above it says the same thing.
        let (chat, fx) = try makeChat([])
        var thread = AgentThread(model: opus, contextTokens: AgentChat.newChatSuggestedAboveTokens + 1)
        thread.requests = [AgentRequestSummary(index: 0, prompt: "p", firstMessageIndex: 0, outcome: outcome, outcomeDetail: nil,
                                               usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
                                               startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0)]
        try AgentChat.write(thread, to: AgentChat.threadURL(store: fx.store, projectID: fx.project.id))
        try chat.load()
        #expect(!chat.suggestsNewChat)
    }

    private struct FlushFailed: Error, Equatable {}

    @Test func aFailingPrepareStepAbortsTheSendBeforeAnythingChanges() async throws {
        let (chat, fx) = try makeChat(editRequest(1), prepare: { throw FlushFailed() })
        await #expect(throws: FlushFailed.self) { try await chat.send("go", model: opus) }
        #expect(fx.backend.requests.isEmpty)
        #expect(AgentSnapshotStore(store: fx.store, projectID: fx.project.id).available().isEmpty)
        #expect(fx.persisted.all.isEmpty)
        #expect(!chat.isRunning && !chat.canUndo)
        let threadURL = AgentChat.threadURL(store: fx.store, projectID: fx.project.id)
        #expect(!FileManager.default.fileExists(atPath: threadURL.path))
    }

    @Test func thePrepareStepRunsOncePerSendBeforeTheModelIsCalled() async throws {
        let order = Spy<String>()
        let holder = Spy<ScriptedBackend>()
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2), prepare: { order.add("prepare") })
        holder.add(fx.backend)
        try await chat.send("a", model: opus)
        #expect(order.all == ["prepare"] && fx.backend.requests.count == 3)
        try await chat.send("b", model: opus)
        #expect(order.all == ["prepare", "prepare"])
    }

    @Test func aSendStartedInACancelledTaskDoesNothing() async throws {
        let (chat, fx) = try makeChat(editRequest(1))
        let task = Task { () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            do { try await chat.send("go", model: opus); return false } catch is CancellationError { return true } catch { return false }
        }
        task.cancel()
        #expect(await task.value, "send must throw CancellationError")
        #expect(fx.backend.requests.isEmpty && fx.persisted.all.isEmpty)
        #expect(AgentSnapshotStore(store: fx.store, projectID: fx.project.id).available().isEmpty)
        #expect(chat.thread == nil)
    }

    @Test func aCorruptThreadFileBlocksSendingUntilNewChatClearsIt() async throws {
        let (chat, fx) = try makeChat(editRequest(1))
        let url = fx.store.directory(fx.project.id).appendingPathComponent("agent/thread.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        await #expect(throws: AgentThreadError.self) { try await chat.send("go", model: opus) }
        #expect(try Data(contentsOf: url) == Data("{ not json".utf8), "a corrupt thread must not be overwritten")
        #expect(fx.backend.requests.isEmpty)
        try chat.newChat(model: opus)
        try await chat.send("go", model: opus)
        #expect(chat.thread?.requests.count == 1)
    }
}

@MainActor @Suite struct AgentChatNextModelTests {
    @Test func aFreshChatRunsOnItsOwnModelNotTheSettingsPick() throws {
        let (chat, _) = try makeChat([])
        #expect(chat.nextRequestModel(selected: .opus) == ModelRef(provider: .anthropic, id: AgentModel.opus.id),
                "no thread yet: the pick")
        try chat.newChat(model: "gpt-5.5", provider: .openai)
        #expect(chat.nextRequestModel(selected: .opus) == ModelRef(provider: .openai, id: "gpt-5.5"),
                "an empty thread already has its model")
        #expect(chat.nextRequestModel(selected: nil) == ModelRef(provider: .openai, id: "gpt-5.5"))
    }
}

@MainActor @Suite struct AgentChatCheckpointTests {
    @Test func aRequestTakesAnAgentCheckpointLabelledWithThePrompt() async throws {
        let (chat, _) = try makeChat(editRequest(1))
        try await chat.send("make a counter", model: opus)
        let only = try #require(chat.checkpoints().first)
        #expect(chat.checkpoints().count == 1)
        #expect(only.meta.kind == .agent && only.meta.label == "make a counter")
    }

    @Test func aNamedManualCheckpointSitsBesideAgentOnesWithoutCollidingAndDoesNotEnableUndo() async throws {
        let (chat, _) = try makeChat(editRequest(1) + editRequest(2))
        let manual = try chat.saveCheckpoint(name: "  Before the redesign ")
        #expect(manual.meta.label == "Before the redesign" && manual.meta.kind == .manual)
        #expect(!chat.canUndo, "Undo reverts agent requests only")
        try await chat.send("first", model: opus)
        let ids = chat.checkpoints().map(\.id)
        #expect(Set(ids).count == 2)
        #expect(chat.canUndo)
    }

    @Test func anEmptyNameFallsBackToADateLabel() throws {
        let (chat, _) = try makeChat([])
        #expect(!(try chat.saveCheckpoint(name: "  ")).meta.label.isEmpty)
    }

    @Test func agentCheckpointsCannotBeDeletedButManualOnesCan() async throws {
        let (chat, _) = try makeChat(editRequest(1))
        try await chat.send("go", model: opus)
        let agent = try #require(chat.checkpoints().first)
        #expect(throws: AgentSnapshotError.notDeletable(agent.id)) { try chat.deleteCheckpoint(id: agent.id) }
        let manual = try chat.saveCheckpoint(name: "keep")
        try chat.deleteCheckpoint(id: manual.id)
        #expect(chat.checkpoints().map(\.id) == [agent.id])
    }

    @Test func restoringTellsTheModelAndResetsTheBaseline() async throws {
        let (chat, fx) = try makeChat(editRequest(1) + editRequest(2))
        try await chat.send("first", model: opus)
        let manual = try chat.saveCheckpoint(name: "Good state")
        try await chat.send("second", model: opus)
        #expect(try fx.store.read(file: "ContentView.swift", in: fx.project.id) == "// v2")
        #expect(try chat.restoreCheckpoint(id: manual.id))
        #expect(try fx.store.read(file: "ContentView.swift", in: fx.project.id) == "// v1")
        let thread = try #require(chat.thread)
        let last = try #require(thread.messages.last)
        #expect(text(of: last) == AgentChat.restoredNote(label: "Good state"))
        #expect(isValidThread(thread.messages))
        #expect(chat.checkpoints().contains { $0.meta.kind == .beforeRestore })

        try await chat.send("third", model: opus)
        let sent = try #require(fx.backend.requests.last?.messages.last)
        #expect(!text(of: sent).contains("Files changed by the user"))
    }
}

@MainActor @Suite struct AgentChatSteerTests {
    private final class Hooked: AgentBackend, @unchecked Sendable {
        let inner: ScriptedBackend
        let onCall: @MainActor @Sendable (Int) -> Void
        init(_ inner: ScriptedBackend, onCall: @escaping @MainActor @Sendable (Int) -> Void) { self.inner = inner; self.onCall = onCall }
        func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                  onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
            await onCall(inner.requests.count + 1)
            return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
        }
    }
    @MainActor private final class ChatBox { var chat: AgentChat? }

    private func steeredChat(at call: Int, text: String) throws -> (AgentChat, Fixture) {
        let box = ChatBox()
        let (chat, fx) = try makeChat(editRequest(1), wrap: { backend in
            Hooked(backend) { n in if n == call { box.chat?.currentRunner?.enqueue(text) } }
        })
        box.chat = chat
        return (chat, fx)
    }

    @Test func aDeliveredMessageIsSavedInTheThreadAsTextAfterTheToolResultsAndInTheRequestsLog() async throws {
        let (chat, _) = try steeredChat(at: 2, text: "make it blue")
        try await chat.send("make a counter", model: opus)
        let thread = try #require(chat.thread)
        #expect(isValidThread(thread.messages))
        let carrier = try #require(thread.messages.first { message in
            message.role == .user && text(of: message).contains("make it blue")
        })
        guard case .toolResult = carrier.content.first, case .text(let steer)? = carrier.content.last else {
            Issue.record("steer is not the trailing text of the tool-result message"); return
        }
        #expect(steer.hasPrefix("The user added this while you were working:"))
        #expect(thread.requests[0].log.contains { $0.kind == .userAdded(text: "make it blue") })
        #expect(try #require(chat.currentRunner).queued.isEmpty)
    }

    @Test func aMessageQueuedDuringTheFinalTurnIsStillReadableFromTheRunnerWhenSendReturns() async throws {
        let (chat, _) = try steeredChat(at: 3, text: "one more thing")
        let summary = try await chat.send("make a counter", model: opus)
        #expect(summary.outcome == "succeeded")
        let runner = try #require(chat.currentRunner)
        #expect(runner.queued.map(\.text) == ["one more thing"])
        let thread = try #require(chat.thread)
        #expect(!thread.messages.contains { text(of: $0).contains("one more thing") })
        #expect(isValidThread(thread.messages))
    }
}
