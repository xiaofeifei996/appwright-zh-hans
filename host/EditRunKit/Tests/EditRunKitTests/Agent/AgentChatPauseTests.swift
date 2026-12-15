import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private struct FakeBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

/// A gate the test opens by hand, so a request really suspends while the app is "in the background".
@MainActor
private final class HandGate: AgentForegroundGate {
    private(set) var reasons: [AgentPauseReason] = []
    private var waiter: CheckedContinuation<Void, any Error>?
    private var isOpen = false
    func open() { isOpen = true; waiter?.resume(); waiter = nil }
    func close() { isOpen = false }
    func waitUntilReady(for reason: AgentPauseReason) async throws {
        reasons.append(reason)
        if isOpen { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiter?.resume(throwing: CancellationError()); self?.waiter = nil }
        }
    }
}

@MainActor
private final class Handler {
    private(set) var requests: [AgentAppRunRequest] = []
    var report = AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready", leftOpen: true)
    /// While set, the handler suspends (the app is "running") until its task is cancelled.
    var holds = false
    private(set) var isInside = false
    private var inside: CheckedContinuation<Void, any Error>?
    var run: AgentRunHandler {
        { [self] request in
            requests.append(request)
            if holds {
                isInside = true
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { inside = $0 }
                } onCancel: {
                    Task { @MainActor [weak self] in self?.inside?.resume(throwing: CancellationError()); self?.inside = nil }
                }
            }
            return report
        }
    }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ body: String = "// a") -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func run(_ id: String) -> ContentBlock { call(id, "run", "{}") }
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(input: 10, output: 2), servedModel: "claude-opus-5-5"))
private let opus = "claude-opus-5-5"

private struct Fixture {
    let store: ProjectStore
    let project: Project
    let backend: ScriptedBackend
    let gate: HandGate
    let handler: Handler
    @MainActor var threadURL: URL { AgentChat.threadURL(store: store, projectID: project.id) }
}

@MainActor
private func makeChat(_ steps: [ScriptedBackend.Step], store existing: (ProjectStore, Project)? = nil,
                      gate: HandGate? = nil, handler: Handler? = nil) throws -> (AgentChat, Fixture) {
    let gate = gate ?? HandGate(), handler = handler ?? Handler()
    let store: ProjectStore, project: Project
    if let existing { (store, project) = existing } else {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatPause-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }
    let backend = ScriptedBackend(steps)
    let chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) },
                         runApp: handler.run, foregroundGate: gate)
    return (chat, Fixture(store: store, project: project, backend: backend, gate: gate, handler: handler))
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

private func toolResults(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

/// A first request that completes, so the second request has a non-zero index and message offset.
private let firstRequest: [ScriptedBackend.Step] = [tools(write("w0", "// v0")), tools(build("b0")), done]

/// Runs request 1 until it pauses, then simulates a kill: the thread file as the app last wrote it is kept, and the
/// chat that was running is finished off so the test leaves nothing suspended.
@MainActor
private func killedWhilePaused(_ secondRequest: [ScriptedBackend.Step])
    async throws -> (store: ProjectStore, project: Project, saved: Data) {
    let (chat, fx) = try makeChat(firstRequest + secondRequest)
    // The first request ends with a final check, which the open gate lets through.
    fx.gate.open()
    try await chat.send("first", model: opus)
    fx.gate.close()
    let sending = Task { try await chat.send("make it better", model: opus) }
    try await settle { chat.pausedFor != nil }
    let saved = try Data(contentsOf: fx.threadURL)
    chat.cancel()
    _ = try await sending.value
    try saved.write(to: fx.threadURL)
    return (fx.store, fx.project, saved)
}

/// Runs a request until its app run is under way, then simulates a kill the way `killedWhilePaused` does.
@MainActor
private func killedWhileRunningApp(_ steps: [ScriptedBackend.Step])
    async throws -> (store: ProjectStore, project: Project) {
    let handler = Handler()
    handler.holds = true
    let gate = HandGate()
    gate.open()
    let (chat, fx) = try makeChat(steps, gate: gate, handler: handler)
    let sending = Task { try await chat.send("make it", model: opus) }
    try await settle { handler.isInside }
    let saved = try Data(contentsOf: fx.threadURL)
    chat.cancel()
    _ = try await sending.value
    try saved.write(to: fx.threadURL)
    return (fx.store, fx.project)
}

// MARK: Tests

@MainActor @Suite struct AgentChatPauseTests {
    @Test func aRunWaitsForTheGateWithTheRequestCheckpointedAndFinishesOnceItOpens() async throws {
        let (chat, fx) = try makeChat([tools(write("w1"), build("b1"), run("r1")), done])
        let sending = Task { try await chat.send("a tracker", model: opus) }
        try await settle { chat.pausedFor != nil }

        #expect(chat.pausedFor == .run && chat.isRunning && !chat.canUndo)
        #expect(fx.handler.requests.isEmpty && fx.backend.requests.count == 1)
        let saved = try AgentThreadCodec.decode(Data(contentsOf: fx.threadURL))
        let pending = try #require(saved.pendingRequest)
        guard case .run(let id, let partial) = pending.waitingFor else { Issue.record("not a run pause"); return }
        #expect(id == "r1" && partial.map(\.toolUseID) == ["w1", "b1"])
        #expect(saved.messages.last?.role == .assistant)

        fx.gate.open()
        let summary = try await sending.value
        #expect(summary.outcome == "succeeded" && summary.runs?.count == 1)
        #expect(fx.handler.requests == [AgentAppRunRequest(seconds: 5, isFinal: false)])
        #expect(chat.pausedFor == nil && chat.thread?.pendingRequest == nil)
    }

    @Test func aRunPausedThenKilledResumesInANewChatWithTheSameRequestAndCounters() async throws {
        let (store, project, _) = try await killedWhilePaused([tools(write("w1"), build("b1"), run("r1")), done])
        let gate = HandGate()
        let (chat, fx) = try makeChat([done], store: (store, project), gate: gate)
        try chat.load()

        guard case .run(let pausedCall, let partial)? = chat.pendingPause else { Issue.record("not paused for a run"); return }
        #expect(pausedCall == "r1" && partial.map(\.toolUseID) == ["w1", "b1"])
        #expect(chat.pausedFor == .run && chat.pendingAsk == nil)
        await #expect(throws: AgentChatError.paused) { try await chat.send("more", model: opus) }
        #expect(try chat.undo() == false)

        let resuming = Task { try await chat.resumePaused() }
        try await settle { !gate.reasons.isEmpty }
        #expect(fx.handler.requests.isEmpty)
        gate.open()
        let summary = try #require(try await resuming.value)

        #expect(summary.index == 1 && summary.prompt == "make it better" && summary.outcome == "succeeded")
        #expect(chat.thread?.requests.count == 2 && chat.thread?.pendingRequest == nil)
        // The partial results and the run's result are answered together, in the message the next request sends.
        let sent = try #require(fx.backend.requests.first)
        #expect(toolResults(sent.messages.last).map(\.id) == ["w1", "b1", "r1"])
        #expect(toolResults(sent.messages.last).last?.text.hasPrefix("outcome: running") == true)
        // Turns carry on: one turn before the pause, one after.
        #expect(chat.currentRunner?.turns == 2)
        #expect(chat.pausedFor == nil && !chat.isRunning)
    }

    @Test func aFinalCheckPausedThenKilledResumesAndRunsTheCheck() async throws {
        let (store, project, _) = try await killedWhilePaused([tools(write("w1"), build("b1")), done])
        let (chat, fx) = try makeChat([], store: (store, project))
        try chat.load()
        #expect(chat.pausedFor == .finalCheck)
        fx.gate.open()
        let summary = try #require(try await chat.resumePaused())

        #expect(summary.index == 1 && summary.outcome == "succeeded")
        #expect(fx.handler.requests == [AgentAppRunRequest(seconds: 5, isFinal: true)])
        #expect(fx.backend.requests.isEmpty)
        #expect(chat.currentRunner?.endLaunch == .leftOpen)
    }

    @Test func aKillWhileTheAppRunsKeepsTheEarlierResultsOnReload() async throws {
        let (store, project) = try await killedWhileRunningApp([tools(write("w1"), build("b1"), run("r1")), done])
        let (chat, _) = try makeChat([], store: (store, project))
        try chat.load()

        guard case .run(let call, let partial)? = chat.pendingPause else { Issue.record("not resumable as a run"); return }
        #expect(call == "r1" && partial.map(\.toolUseID) == ["w1", "b1"])
        chat.cancel()
        let answers = toolResults(chat.thread?.messages.last)
        #expect(answers.map(\.id) == ["w1", "b1", "r1"])
        #expect(answers[0].text != AgentRunner.notRun && answers[1].text != AgentRunner.notRun)
        #expect(answers[2].text == AgentRunner.notRun)
    }

    @Test func aKillDuringTheFinalCheckReloadsAsAFinalCheckPause() async throws {
        let (store, project) = try await killedWhileRunningApp([tools(write("w1"), build("b1")), done])
        let (chat, _) = try makeChat([], store: (store, project))
        try chat.load()
        #expect(chat.pendingPause == .finalCheck && chat.pausedFor == .finalCheck)
    }

    @Test func cancellingAReloadedRunPauseKeepsTheRealResultsAndLeavesAValidThread() async throws {
        let (store, project, _) = try await killedWhilePaused([tools(write("w1"), build("b1"), run("r1")), done])
        let (chat, fx) = try makeChat([], store: (store, project))
        try chat.load()
        chat.cancel()

        #expect(chat.pausedFor == nil && chat.pendingPause == nil)
        let thread = try #require(chat.thread)
        #expect(thread.pendingRequest == nil && thread.requests.map(\.outcome) == ["succeeded", "cancelled"])
        let answers = toolResults(thread.messages.last)
        #expect(answers.map(\.id) == ["w1", "b1", "r1"])
        #expect(answers[0].text != AgentRunner.notRun && answers[2].text == AgentRunner.notRun)
        #expect(try AgentThreadCodec.decode(Data(contentsOf: fx.threadURL)) == thread)
    }

    @Test func cancellingALivePauseEndsCancelledWithAValidThread() async throws {
        let (chat, fx) = try makeChat([tools(write("w1"), build("b1"), run("r1")), done])
        let sending = Task { try await chat.send("p", model: opus) }
        try await settle { chat.pausedFor != nil }
        chat.cancel()
        let summary = try await sending.value

        #expect(summary.outcome == "cancelled" && fx.handler.requests.isEmpty)
        #expect(chat.pausedFor == nil && chat.thread?.pendingRequest == nil)
        let thread = try #require(chat.thread)
        #expect(toolResults(thread.messages.last).map(\.id) == ["w1", "b1", "r1"])
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)) == thread)
        #expect(!summary.log.contains { $0.kind == .stoppedInBackground })
    }

    @Test func aBackgroundExpiryCancelsLikeCancelAndRecordsTheStoppedRow() async throws {
        let (chat, _) = try makeChat([tools(write("w1"), build("b1")), done])
        let sending = Task { try await chat.send("p", model: opus) }
        try await settle { chat.pausedFor != nil }
        chat.cancel(reason: .backgroundExpired)
        let summary = try await sending.value

        #expect(summary.outcome == "cancelled")
        #expect(summary.log.filter { $0.kind == .stoppedInBackground }.count == 1)
        #expect(chat.thread?.requests.last?.log.contains { $0.kind == .stoppedInBackground } == true)
        let thread = try #require(chat.thread)
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)) == thread)
    }

    @Test func aBackgroundExpiryOnAReloadedPauseAddsTheRowToItsCancelledSummary() async throws {
        let (store, project, _) = try await killedWhilePaused([tools(write("w1"), build("b1")), done])
        let (chat, _) = try makeChat([], store: (store, project))
        try chat.load()
        chat.cancel(reason: .backgroundExpired)
        #expect(chat.thread?.requests.last?.outcome == "cancelled")
        #expect(chat.thread?.requests.last?.log.last?.kind == .stoppedInBackground)
    }
}
