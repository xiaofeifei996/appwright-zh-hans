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

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ body: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func writeFile(_ id: String, _ name: String, _ body: String = "// a") -> ContentBlock {
    call(id, "write_file", #"{"name":"\#(name)","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func ask(_ id: String) -> ContentBlock {
    call(id, "ask_user", #"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false},{"id":"q2","question":"Name?","options":[],"allow_text":true}]}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))

private let thinking = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"Zm9v==","z":1.0}"#))
private let opus = "claude-opus-5-5"
private let answers = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", youDecide: true)]

private struct Fixture {
    let store: ProjectStore
    let project: Project
    let backend: ScriptedBackend
    let persisted: Spy<AgentThread>
    @MainActor var threadURL: URL { AgentChat.threadURL(store: store, projectID: project.id) }
}

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], store existing: (ProjectStore, Project)? = nil)
    throws -> (AgentChat, Fixture) {
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatAsk-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let backend = ScriptedBackend(steps)
    let persisted = Spy<AgentThread>()
    let url = AgentChat.threadURL(store: store, projectID: project.id)
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true }, backend: { _ in backend },
                         clock: { Date(timeIntervalSince1970: 5_000) },
                         persist: { thread in persisted.add(thread); try AgentChat.write(thread, to: url) })
    return (chat, Fixture(store: store, project: project, backend: backend, persisted: persisted))
}

/// Lets the main actor run other work until `condition` holds, with no wall-clock waiting.
@MainActor
private func settle(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<20_000 {
        if condition() { return }
        await Task.yield()
    }
    throw SettleTimeout()
}
private struct SettleTimeout: Error {}

private func texts(_ message: AgentMessage?) -> String {
    (message?.content ?? []).compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
}

private func toolResults(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

/// A first request that completes, so the second request has a non-zero index and message offset.
private let firstRequest: [ScriptedBackend.Step] = [tools(write("w0", "// v0")), tools(build("b0")), done]

/// Runs request 1 until it is asking, then simulates a kill: the thread file as the app last wrote it is kept, and
/// the chat that was running is finished off cleanly so the test leaves nothing suspended.
@MainActor
private func killedWhileAsking(
    secondRequest: [ScriptedBackend.Step] = [tools(thinking, ask("a1")), done]
) async throws -> (store: ProjectStore, project: Project, saved: Data, chat: AgentChat) {
    let (chat, fx) = try makeChat(firstRequest + secondRequest)
    try await chat.send("first", model: opus)
    let sending = Task { try await chat.send("make it better", model: opus) }
    try await settle { chat.pendingAsk != nil }
    let saved = try Data(contentsOf: fx.threadURL)
    chat.cancel()
    _ = try await sending.value
    try saved.write(to: fx.threadURL)
    return (fx.store, fx.project, saved, chat)
}

// MARK: Tests

@MainActor @Suite struct AgentChatQuestionsTests {
    @Test func theContextSizeIsSavedWithEachCheckpointNotOnlyWhenTheRequestEnds() async throws {
        let (chat, fx) = try makeChat([tools(ask("a1")), done])
        let sending = Task { try await chat.send("a tracker", model: opus) }
        try await settle { chat.pendingAsk != nil }
        // The ask turn's usage is input 10 with no cache: the header can show it while the user is asked.
        #expect(try #require(fx.persisted.all.last).contextTokens == 10)
        #expect(chat.thread?.contextTokens == 10)
        _ = try await chat.answer(answers)
        _ = try await sending.value
    }

    @Test func askingPausesTheRequestAndAnsweringContinuesItInProcess() async throws {
        let (chat, fx) = try makeChat([tools(ask("a1")), tools(write("w1", "// v1")), tools(build("b1")), done])
        let sending = Task { try await chat.send("a tracker", model: opus) }
        try await settle { chat.pendingAsk != nil }

        #expect(chat.isAwaitingAnswer && chat.isRunning && !chat.canUndo)
        #expect(chat.pendingAsk?.questions.map(\.id) == ["q1", "q2"])
        let waiting = try #require(fx.persisted.all.last)
        #expect(waiting.messages.last?.role == .assistant)
        #expect(waiting.pendingRequest?.index == 0 && waiting.pendingRequest?.prompt == "a tracker")
        #expect(fx.backend.requests.count == 1)

        let returned = try await chat.answer(answers)
        #expect(returned == nil)
        #expect(chat.pendingAsk == nil)
        let summary = try await sending.value
        #expect(summary.index == 0 && summary.outcome == "succeeded")
        #expect(summary.questions == [QuestionRound(asked: 2, answered: 1)])
        #expect(summary.log.contains { $0.kind == .askedQuestions(count: 2) })
        #expect(chat.thread?.pendingRequest == nil)
        #expect(fx.persisted.all.last?.pendingRequest == nil)
        let second = try #require(fx.backend.requests.dropFirst().first)
        #expect(toolResults(second.messages.last).first?.text == AskUser.result(
            for: try #require(waiting.messages.last).askQuestions, answers: answers))
    }

    @Test func aRelaunchedChatShowsTheAskAgainAndAnsweringContinuesTheSameRequest() async throws {
        let (store, project, saved, _) = try await killedWhileAsking()
        let savedThread = try AgentThreadCodec.decode(saved)
        let (chat, fx) = try makeChat([tools(write("w2", "// v2")), tools(build("b2")), done], store: (store, project))
        try chat.load()

        #expect(chat.pendingAsk?.toolUseID == "a1")
        #expect(chat.thread?.requests.count == 1)
        #expect(chat.canUndo == false)
        let pending = try #require(savedThread.pendingRequest)
        #expect(pending.index == 1)

        let summary = try #require(try await chat.answer(answers))
        #expect(summary.index == 1 && summary.prompt == "make it better" && summary.outcome == "succeeded")
        #expect(summary.firstMessageIndex == pending.firstMessageIndex)
        #expect(chat.thread?.requests.map(\.index) == [0, 1])
        #expect(chat.thread?.pendingRequest == nil && chat.pendingAsk == nil)

        // The model sees the saved thread plus the answer, and nothing else: the paused request (its thinking block
        // included) unchanged, and the request before it compacted as on any later request.
        let sent = try #require(fx.backend.requests.first).messages
        #expect(Array(sent.dropLast()) == APIHistory.compact(savedThread.messages, requestStart: pending.firstMessageIndex))
        #expect(Array(sent[pending.firstMessageIndex..<(sent.count - 1)]) == Array(savedThread.messages[pending.firstMessageIndex...]))
        #expect(toolResults(sent.last).map(\.id) == ["a1"] && sent.last?.role == .user)
        // Counters continue: the pre-kill turns are in the same log.
        let turnNumbers = summary.log.compactMap { entry -> Int? in
            if case .turnUsage(let turn, _, _) = entry.kind { turn } else { nil }
        }
        #expect(turnNumbers == [1, 2, 3, 4])
        #expect(summary.usage.input == 40)
        #expect(summary.questions == [QuestionRound(asked: 2, answered: 1)])
    }

    @Test func aResumedAnswerTellsTheAgentWhichFilesTheUserEditedSinceTheCheckpoint() async throws {
        let (store, project, _, _) = try await killedWhileAsking(secondRequest: [tools(writeFile("w1", "A.swift")), tools(ask("a1")), done])
        try store.write(file: "ContentView.swift", contents: "// edited by the user", in: project.id)
        let (chat, fx) = try makeChat([tools(build("b2")), done], store: (store, project))
        try chat.load()
        try await chat.answer(answers)

        let sent = try #require(fx.backend.requests.first?.messages.last)
        #expect(sent.role == .user)
        #expect(toolResults(sent).map(\.id) == ["a1"])
        guard case .toolResult? = sent.content.first else { Issue.record("the tool_result must come first"); return }
        #expect(texts(sent) == "Files changed by the user since your last turn: ContentView.swift")
    }

    @Test func aResumedAnswerAddsNoNoteWhenNothingChangedAndNeverBlamesTheAgentsOwnWrites() async throws {
        let (store, project, _, _) = try await killedWhileAsking(secondRequest: [tools(writeFile("w1", "A.swift")), tools(ask("a1")), done])
        let (chat, fx) = try makeChat([tools(build("b2")), done], store: (store, project))
        try chat.load()
        try await chat.answer(answers)

        let sent = try #require(fx.backend.requests.first?.messages.last)
        #expect(sent.content.count == 1 && toolResults(sent).count == 1)
    }

    @Test func aResumedRequestCanAskAgainAndTheSameAnswerCallReturnsTheSummary() async throws {
        let (store, project, _, _) = try await killedWhileAsking()
        let (chat, _) = try makeChat([tools(ask("a2")), tools(write("w2", "// v2")), tools(build("b2")), done],
                                     store: (store, project))
        try chat.load()
        let resuming = Task { try await chat.answer(answers) }
        try await settle { chat.pendingAsk?.toolUseID == "a2" }
        #expect(chat.thread?.pendingRequest?.index == 1)

        #expect(try await chat.answer(answers) == nil)
        let summary = try #require(try await resuming.value)
        #expect(summary.index == 1 && summary.outcome == "succeeded")
        #expect(summary.log.filter { $0.kind == .askedQuestions(count: 2) }.count == 2)
    }

    @Test func aDanglingNonAskTailIsClosedAndSavedOnLoad() throws {
        let (chat, fx) = try makeChat([])
        let dangling = AgentThread(model: opus, messages: [
            AgentMessage(role: .user, content: [.text("go")]),
            AgentMessage(role: .assistant, content: [write("w1", "x"), build("b1")]),
        ])
        try AgentChat.write(dangling, to: fx.threadURL)
        try chat.load()

        #expect(chat.pendingAsk == nil)
        #expect(toolResults(chat.thread?.messages.last).map(\.text) == [AgentRunner.notRun, AgentRunner.notRun])
        let onDisk = try AgentThreadCodec.decode(Data(contentsOf: fx.threadURL))
        #expect(onDisk == chat.thread)
    }

    @Test func sendingWhileAnAskIsPendingThrowsAndChangesNothing() async throws {
        let (store, project, _, _) = try await killedWhileAsking()
        let (chat, fx) = try makeChat([done], store: (store, project))
        let before = try Data(contentsOf: fx.threadURL)
        await #expect(throws: AgentChatError.awaitingAnswer) { try await chat.send("more", model: opus) }
        #expect(try Data(contentsOf: fx.threadURL) == before)
        #expect(fx.backend.requests.isEmpty)
        #expect(try chat.undo() == false)
        #expect(chat.pendingAsk != nil)
    }

    @Test func cancellingAPendingAskWithNoLiveRunnerClosesTheThreadWithACancelledSummary() async throws {
        let (store, project, _, _) = try await killedWhileAsking()
        let (chat, fx) = try makeChat([], store: (store, project))
        try chat.load()
        chat.cancel()

        #expect(chat.pendingAsk == nil)
        let thread = try #require(chat.thread)
        #expect(thread.pendingRequest == nil)
        #expect(thread.requests.map(\.outcome) == ["succeeded", "cancelled"])
        #expect(toolResults(thread.messages.last).first?.text == AgentRunner.notRun)
        #expect(try AgentThreadCodec.decode(Data(contentsOf: fx.threadURL)) == thread)
        #expect(chat.canUndo)
    }

    @Test func cancellingWhileAskingEndsTheRequestCancelledAndClearsTheQuestion() async throws {
        let (chat, _) = try makeChat([tools(ask("a1")), done])
        let sending = Task { try await chat.send("p", model: opus) }
        try await settle { chat.pendingAsk != nil }
        chat.cancel()
        let summary = try await sending.value

        #expect(summary.outcome == "cancelled")
        #expect(chat.pendingAsk == nil && !chat.isRunning)
        #expect(chat.thread?.pendingRequest == nil)
        #expect(toolResults(chat.thread?.messages.last).first?.text == AgentRunner.notRun)
    }

    @Test func cancellingTheSendingTaskWhileAskingReleasesTheQuestionToo() async throws {
        // The host tears a session down by cancelling its request task, not by calling `AgentChat.cancel()`.
        let (chat, _) = try makeChat([tools(ask("a1")), done])
        let sending = Task { try await chat.send("p", model: opus) }
        try await settle { chat.pendingAsk != nil }
        sending.cancel()
        let summary = try await sending.value

        #expect(summary.outcome == "cancelled")
        #expect(chat.pendingAsk == nil && !chat.isRunning)
        #expect(toolResults(chat.thread?.messages.last).first?.text == AgentRunner.notRun)
    }

    @Test func invalidAnswersAreRejectedAndTheQuestionStaysPending() async throws {
        let (chat, _) = try makeChat([tools(ask("a1")), tools(build("b1")), done])
        let sending = Task { try await chat.send("p", model: opus) }
        try await settle { chat.pendingAsk != nil }

        await #expect(throws: AgentChatError.self) { try await chat.answer([AgentAnswer(questionID: "q1", choice: "Purple")]) }
        #expect(chat.pendingAsk != nil)
        _ = try await chat.answer(answers)
        _ = try await sending.value
    }

    @Test func answeringWithNothingPendingThrows() async throws {
        let (chat, _) = try makeChat([])
        await #expect(throws: AgentChatError.noPendingQuestion) { try await chat.answer(answers) }
    }

    @Test func cancellingAReloadedAskAbsorbsTheAgentsOwnWritesIntoTheBaseline() async throws {
        let (store, project, _, _) = try await killedWhileAsking(secondRequest: [tools(writeFile("w1", "A.swift")), tools(ask("a1")), done])
        let (chat, fx) = try makeChat([tools(build("b9")), done], store: (store, project))
        try chat.load()
        chat.cancel()
        try await chat.send("again", model: opus)

        let sent = texts(fx.backend.requests.first?.messages.last)
        #expect(!sent.contains("Files changed by the user"))
        #expect(chat.thread?.requests.map(\.outcome) == ["succeeded", "cancelled", "succeeded"])
    }

    @Test func aPendingRequestClosedOnLoadAbsorbsTheAgentsOwnWritesIntoTheBaseline() async throws {
        let (store, project, saved, _) = try await killedWhileAsking(secondRequest: [tools(writeFile("w1", "A.swift")), tools(ask("a1")), done])
        // The saved ask is no longer valid, so loading closes the paused request instead of resuming it.
        var broken = try AgentThreadCodec.decode(saved)
        let bad = ContentBlock.toolUse(id: "a1", name: "ask_user", input: try JSONValue.parse(#"{"questions":[]}"#), rawInput: #"{"questions":[]}"#)
        broken.messages[broken.messages.count - 1] = AgentMessage(role: .assistant, content: [bad])
        try AgentChat.write(broken, to: AgentChat.threadURL(store: store, projectID: project.id))

        let (chat, fx) = try makeChat([tools(build("b9")), done], store: (store, project))
        try chat.load()
        #expect(chat.pendingAsk == nil && chat.thread?.pendingRequest == nil)
        try await chat.send("again", model: opus)
        let sent = texts(fx.backend.requests.first?.messages.last)
        #expect(!sent.contains("Files changed by the user"))
    }

    @Test func closingAStalePendingRequestRefreshesTheContextSize() throws {
        let (chat, fx) = try makeChat([])
        let progress = AgentRunner.Progress(log: [AgentLogEntry(id: 0, kind: .turnUsage(
            turn: 1, usage: TokenUsage(input: 400, output: 9, cacheRead: 90, cacheWrite: 10), costUSD: nil))])
        let stale = AgentThread(model: opus, messages: [
            AgentMessage(role: .user, content: [.text("go")]), AgentMessage(role: .assistant, content: [.text("ok")])],
            contextTokens: 7, pendingRequest: AgentPendingRequest(index: 0, prompt: "p", firstMessageIndex: 0,
                                                                  startedAt: Date(timeIntervalSince1970: 0), progress: progress))
        try AgentChat.write(stale, to: fx.threadURL)
        try chat.load()
        #expect(chat.thread?.contextTokens == 500)
        #expect(chat.thread?.baselineHashes != nil)
    }

    @Test func startingANewChatClearsAPendingAsk() async throws {
        let (store, project, _, _) = try await killedWhileAsking()
        let (chat, _) = try makeChat([], store: (store, project))
        try chat.load()
        try chat.newChat(model: opus)
        #expect(chat.pendingAsk == nil && chat.thread?.messages.isEmpty == true && chat.thread?.pendingRequest == nil)
    }
}

private extension AgentMessage {
    var askQuestions: [AgentQuestion] {
        for case .toolUse(_, "ask_user", let input, _) in content {
            if case .success(let questions) = AskUser.validate(input) { return questions }
        }
        return []
    }
}

@MainActor @Suite struct AgentChatDiscardTests {
    @Test func discardingAReloadedAskWritesNothingEvenAfterTheProjectIsDeleted() async throws {
        let (store, project, _, _) = try await killedWhileAsking()
        let (chat, fx) = try makeChat([], store: (store, project))
        try chat.load()
        #expect(chat.pendingAsk != nil)
        let writesBefore = fx.persisted.all.count

        try store.delete(project.id)
        chat.discard()

        #expect(fx.persisted.all.count == writesBefore)
        #expect(!FileManager.default.fileExists(atPath: fx.threadURL.deletingLastPathComponent().path))
        #expect(chat.pendingAsk == nil)
    }

    @Test func discardingARunningAskStopsTheRunAndNothingIsSavedAfterwards() async throws {
        let (chat, fx) = try makeChat([tools(ask("a1")), done])
        let sending = Task { try await chat.send("a tracker", model: opus) }
        try await settle { chat.pendingAsk != nil }
        let writesBefore = fx.persisted.all.count

        try fx.store.delete(fx.project.id)
        chat.discard()
        _ = try? await sending.value

        #expect(!chat.isRunning && chat.pendingAsk == nil)
        #expect(fx.persisted.all.count == writesBefore)
        #expect(!FileManager.default.fileExists(atPath: fx.threadURL.deletingLastPathComponent().path))
    }
}
