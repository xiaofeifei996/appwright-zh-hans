import Testing
import Foundation
@testable import EditRunKit

// A first request killed mid-run (s14, device): `thread.json` held the prompt, an ask_user round with the user's answers
// and a design_guide/read_file round, but no request summary and no pending record. The fixture is that file as it came
// off the device.

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let done: ScriptedBackend.Step = .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(),
                                                         servedModel: "claude-sonnet-5-5"))
private func toolTurn(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-sonnet-5-5"))
}
/// A turn that writes a file, builds and finishes.
private let editAndFinish: [ScriptedBackend.Step] = [
    toolTurn(.toolUse(id: "w", name: "write_file", input: try? JSONValue.parse(#"{"name":"ContentView.swift","contents":"// v"}"#),
                      rawInput: #"{"name":"ContentView.swift","contents":"// v"}"#)),
    toolTurn(.toolUse(id: "b", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")),
    done,
]
private let t0 = Date(timeIntervalSince1970: 5_000)
private let deviceFilePrompt = "A beautifully designed finger painting app with multiple tools and the ability to save and open drawings."

/// Runs `onTurn` when the backend is first called, then plays the script: the moment a request is under way.
private final class ProbeBackend: AgentBackend, @unchecked Sendable {
    let inner: ScriptedBackend
    private let onTurn: @Sendable () -> Void
    init(_ inner: ScriptedBackend, onTurn: @escaping @Sendable () -> Void) { self.inner = inner; self.onTurn = onTurn }
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        if inner.requests.isEmpty { onTurn() }
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project
    var threadURL: URL { AgentChat.threadURL(store: store, projectID: project.id) }
    var metaURL: URL { threadURL.deletingLastPathComponent().appendingPathComponent("meta.json") }

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("InterruptedTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }

    /// The device file, with its baseline set to the project's current files so the user "edited nothing" since.
    func seedDeviceThread() throws {
        let url = try #require(Bundle.module.url(forResource: "interrupted-first-request-thread", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        var thread = try AgentThreadCodec.decode(Data(contentsOf: url))
        let order = try store.load(project.id).fileOrder
        var contents: [String: String] = [:]
        for name in order { contents[name] = try store.read(file: name, in: project.id) }
        thread.baselineHashes = FileHashes.compute(contents)
        try AgentChat.write(thread, to: threadURL)
    }

    func chat(_ steps: [ScriptedBackend.Step] = [done], probe: (@Sendable () -> Void)? = nil) -> (AgentChat, ScriptedBackend) {
        let scripted = ScriptedBackend(steps)
        let wrapped: any AgentBackend = probe.map { ProbeBackend(scripted, onTurn: $0) } ?? scripted
        return (AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                          backend: { _ in wrapped }, clock: { t0 }), scripted)
    }
}

private func texts(_ messages: [AgentMessage]) -> [String] {
    messages.flatMap { $0.content.compactMap { if case .text(let t) = $0 { t } else { nil } } }
}

@MainActor @Suite struct AgentChatInterruptedTests {
    @Test func loadShowsTheInterruptedFirstRequestWithItsPromptAndTranscript() throws {
        let rig = try Rig()
        try rig.seedDeviceThread()
        let (chat, _) = rig.chat()
        try chat.load()

        let interrupted = try #require(chat.interrupted)
        #expect(interrupted.index == 0)
        #expect(interrupted.prompt == deviceFilePrompt)
        let calls = interrupted.log.compactMap { entry -> String? in
            if case .toolCall(let name, let target) = entry.kind { [name, target].compactMap { $0 }.joined(separator: " ") } else { nil }
        }
        #expect(calls == ["ask_user", "design_guide overview", "design_guide controls", "read_file App.swift"])
        #expect(chat.pendingAsk == nil && chat.pendingPause == nil)
        #expect(chat.thread?.requests.isEmpty == true)
    }

    @Test func continueRunsTheNextTurnOnTheSavedMessagesWithoutRetypingThePrompt() async throws {
        let rig = try Rig()
        try rig.seedDeviceThread()
        let saved = try AgentThreadCodec.decode(Data(contentsOf: rig.threadURL)).messages
        let (chat, backend) = rig.chat(editAndFinish)
        try chat.load()

        let summary = try #require(try await chat.continueInterrupted())
        #expect(backend.requests[0].messages == saved)
        #expect(texts(backend.requests[0].messages).filter { $0.contains("finger painting") }.count == 1)
        #expect(summary.index == 0 && summary.prompt == deviceFilePrompt && summary.outcome == "succeeded")
        #expect(chat.interrupted == nil)
        #expect(chat.thread?.requests.count == 1)
        // The transcript so far leads the request's log, so the history shows all of it.
        #expect(summary.log.first.map { if case .toolCall("ask_user", _) = $0.kind { true } else { false } } == true)
    }

    @Test func continueClosesCallsLeftOpenBeforeTheNextTurn() async throws {
        let rig = try Rig()
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("make a counter")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "r1", name: "read_file", input: try JSONValue.parse(#"{"name":"App.swift"}"#),
                                                              rawInput: #"{"name":"App.swift"}"#)]),
        ]
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        let (chat, backend) = rig.chat()
        try chat.load()
        #expect(chat.interrupted?.prompt == "make a counter")

        try await chat.continueInterrupted()
        let sent = backend.requests[0].messages
        #expect(sent.count == 3 && sent[2].role == .user)
        #expect(sent[2].content == [.toolResult(toolUseID: "r1", text: AgentRunner.notRun, isError: true)])
    }

    @Test func typingANewMessageStartsProperlyAndKeepsTheOldPromptOnce() async throws {
        let rig = try Rig()
        try rig.seedDeviceThread()
        let (chat, backend) = rig.chat()
        try chat.load()

        try await chat.send("make the brush bigger", model: "claude-sonnet-5-5")
        let sent = backend.requests[0].messages
        #expect(sent.count == 5)
        #expect(texts(sent).filter { $0.contains("finger painting") }.count == 1)
        #expect(texts(sent).last?.contains("make the brush bigger") == true)
        let requests = try #require(chat.thread?.requests)
        #expect(requests.map(\.index) == [0, 1])
        #expect(requests[0].prompt == deviceFilePrompt && requests[0].outcome == "interrupted")
        #expect(requests[1].prompt == "make the brush bigger")
        #expect(chat.interrupted == nil)
    }

    @Test func retypingOverARequestThatNeverGotAReplyDoesNotSendThePromptTwice() async throws {
        let rig = try Rig()
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread = thread.appendingUserText("make a counter\n\nThe project currently contains these files:\n- App.swift")
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        let (chat, backend) = rig.chat()
        try chat.load()
        #expect(chat.interrupted?.prompt == "make a counter")

        try await chat.send("make a counter", model: "claude-sonnet-5-5")
        let sent = backend.requests[0].messages
        #expect(sent.count == 1)
        #expect(texts(sent).joined(separator: "\n").components(separatedBy: "make a counter").count == 2)
        #expect(chat.thread?.requests.map(\.index) == [0])
    }

    @Test func theChatsMetaIsWrittenWhenTheFirstRequestIsSent() async throws {
        let rig = try Rig()
        let metaURL = rig.metaURL
        let seen = Seen<AgentChatMeta>()
        let (chat, _) = rig.chat(probe: { seen.set(AgentChatMeta.read(metaURL)) })
        try await chat.send("A finger painting app", model: "claude-sonnet-5-5")

        // Already there when the model was first called, before any request had finished.
        let early = try #require(seen.value)
        #expect(early.requestCount == 0)
        #expect(early.title == ChatTitle.fallback(prompt: "A finger painting app") && early.titleSource == .prompt)
        #expect(early.id == chat.chatID)
    }

    @Test func aLaterRequestKilledMidRunComesBackAsInterruptedToo() async throws {
        let rig = try Rig()
        let url = rig.threadURL
        let (first, _) = rig.chat()
        try await first.send("first", model: "claude-sonnet-5-5")

        let onDisk = Seen<Data>()
        let (second, _) = rig.chat(probe: { onDisk.set(try? Data(contentsOf: url)) })
        try await second.send("second", model: "claude-sonnet-5-5")
        // The app dies a moment into the second request: the file is what the first model call found.
        try #require(onDisk.value).write(to: url)

        let (relaunched, backend) = rig.chat()
        try relaunched.load()
        let interrupted = try #require(relaunched.interrupted)
        #expect(interrupted.index == 1 && interrupted.prompt == "second")
        #expect(relaunched.thread?.requests.map(\.index) == [0])

        try await relaunched.continueInterrupted()
        #expect(relaunched.thread?.requests.map(\.index) == [0, 1])
        #expect(texts(backend.requests[0].messages).filter { $0.contains("second") }.count == 1)
    }

    /// A thread whose trailing user message already held `lead`, with the interrupted request's prompt joined onto it
    /// the way `send` does, saved as a killed-before-reply request.
    private func seedJoinedRequest(_ rig: Rig, lead: [ContentBlock]) throws -> AgentThread {
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("first")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "q", name: "ask_user", input: try? JSONValue.parse("{}"), rawInput: "{}")]),
            AgentMessage(role: .user, content: lead),
        ]
        thread = thread.appendingUserText("second")
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "second", firstMessageIndex: 2, startedAt: t0)
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        return thread
    }

    @Test func abandoningARequestJoinedOntoToolResultsKeepsTheResults() async throws {
        let rig = try Rig()
        _ = try seedJoinedRequest(rig, lead: [.toolResult(toolUseID: "q", text: "cancelled", isError: true)])
        let (chat, backend) = rig.chat()
        try chat.load()
        #expect(chat.interrupted?.prompt == "second")

        try await chat.send("third", model: "claude-sonnet-5-5")
        let sent = backend.requests[0].messages
        let results = sent.flatMap(\.content).filter { if case .toolResult = $0 { true } else { false } }
        #expect(results.count == 1)
        #expect(texts(sent).filter { $0.contains("second") }.isEmpty)
        #expect(texts(sent).filter { $0.contains("third") }.count == 1)
        // The saved thread still validates, so the chat reopens.
        _ = try AgentThreadCodec.decode(AgentThreadCodec.encode(#require(chat.thread)))
    }

    @Test func abandoningARequestJoinedOntoAnUndoNoteKeepsTheNote() async throws {
        let rig = try Rig()
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("first")]),
            AgentMessage(role: .assistant, content: [.text("done")]),
            AgentMessage(role: .user, content: [.text(AgentChat.undoNote)]),
        ]
        thread = thread.appendingUserText("second")
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "second", firstMessageIndex: 2, startedAt: t0)
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        let (chat, backend) = rig.chat()
        try chat.load()

        try await chat.send("third", model: "claude-sonnet-5-5")
        let sent = backend.requests[0].messages
        #expect(texts(sent).contains(AgentChat.undoNote))
        #expect(texts(sent).filter { $0.contains("second") }.isEmpty)
        #expect(texts(sent).filter { $0.contains("third") }.count == 1)
    }

    @Test func abandoningARequestThatHadAttachmentsRemovesThemWithItsText() async throws {
        let rig = try Rig()
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 10)
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("first")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "q", name: "ask_user", input: try? JSONValue.parse("{}"), rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "q", text: "cancelled", isError: true)]),
        ]
        thread = thread.appendingUserContent([.attachment(shot), .text("second")])
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "second", firstMessageIndex: 2, startedAt: t0)
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        let (chat, backend) = rig.chat()
        try chat.load()

        try await chat.send("third", model: "claude-sonnet-5-5")
        let sent = try #require(chat.thread).messages
        _ = backend
        #expect(!sent.flatMap(\.content).contains(.attachment(shot)), "no attachment is left without its text")
        #expect(sent[2].content.count == 2, "the tool result and the new text")
        #expect(texts(sent).filter { $0.contains("second") }.isEmpty)
    }

    @Test func abandoningAFirstRequestWithAttachmentsLeavesNoStrayMessage() async throws {
        let rig = try Rig()
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 10)
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread = thread.appendingUserContent([.attachment(shot), .text("first")])
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "first", firstMessageIndex: 0, startedAt: t0)
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
        let (chat, backend) = rig.chat()
        try chat.load()

        try await chat.send("again", model: "claude-sonnet-5-5")
        let sent = try #require(chat.thread).messages
        _ = backend
        #expect(sent.first?.content.count == 1)
        #expect(!sent.flatMap(\.content).contains(.attachment(shot)))
        #expect(texts(sent).filter { $0.contains("again") }.count == 1)
    }

    @Test func undoIsUnavailableWhileARequestIsInterrupted() async throws {
        let rig = try Rig()
        let (first, _) = rig.chat()
        try await first.send("first", model: "claude-sonnet-5-5")
        let (second, _) = rig.chat()
        try second.load()
        #expect(second.canUndo)

        let (killed, _) = rig.chat()
        try rig.seedDeviceThread()
        try killed.load()
        #expect(killed.interrupted != nil)
        #expect(!killed.canUndo)
    }

    @Test func aFinishedChatIsNotInterruptedAfterUndo() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat()
        try await chat.send("first", model: "claude-sonnet-5-5")
        try chat.undo()
        let (reloaded, _) = rig.chat()
        try reloaded.load()
        #expect(reloaded.interrupted == nil)
    }

    // MARK: Continue keeps what the killed request already did

    /// A request killed after one tool round: the prompt, the model's call and its result.
    private func seedKilledAfter(_ rig: Rig, tool name: String, input: String) throws {
        var thread = AgentThread.new(model: "claude-sonnet-5-5")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("change it")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: name, input: try? JSONValue.parse(input), rawInput: input)]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "t1", text: "ok", isError: false)]),
        ]
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "change it", firstMessageIndex: 0, startedAt: t0)
        thread.nextSnapshot = 1
        try AgentChat.write(thread, to: rig.threadURL)
    }

    @Test func continuingAfterAWriteThatEndsWithTextIsStillNudgedToBuild() async throws {
        let rig = try Rig()
        try seedKilledAfter(rig, tool: "write_file", input: #"{"name":"ContentView.swift","contents":"// v"}"#)
        let (chat, backend) = rig.chat([done, toolTurn(.toolUse(id: "b", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")), done])
        try chat.load()

        let summary = try #require(try await chat.continueInterrupted())
        #expect(summary.outcome == "succeeded")
        #expect(backend.requests.count == 3)
        #expect(texts(backend.requests[1].messages).contains { $0.contains(AgentRunner.nudge) })
    }

    @Test func continuingAfterOnlyReadsCanEndAsAnAnswer() async throws {
        let rig = try Rig()
        try seedKilledAfter(rig, tool: "read_file", input: #"{"name":"ContentView.swift"}"#)
        let (chat, backend) = rig.chat([done])
        try chat.load()

        let summary = try #require(try await chat.continueInterrupted())
        #expect(summary.outcome == "answered")
        #expect(backend.requests.count == 1)
    }
}

private final class Seen<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    func set(_ value: T?) { lock.withLock { stored = value } }
    var value: T? { lock.withLock { stored } }
}
