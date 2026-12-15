import Testing
import Foundation
@testable import EditRunKit

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var builds = 0
    private var held: CheckedContinuation<Void, Never>?
    private var holds = false
    var buildCount: Int { lock.lock(); defer { lock.unlock() }; return builds }
    var isHolding: Bool { lock.lock(); defer { lock.unlock() }; return held != nil }

    /// Makes the next build suspend until `release()`, so a request is really mid-tools when the test cancels it.
    func holdNextBuild() { lock.lock(); holds = true; lock.unlock() }
    func release() { lock.lock(); let waiter = held; held = nil; lock.unlock(); waiter?.resume() }

    func build(projectID: UUID) async -> AgentBuildResult {
        lock.lock(); builds += 1; let shouldHold = holds; holds = false; lock.unlock()
        if shouldHold { await withCheckedContinuation { c in lock.lock(); held = c; lock.unlock() } }
        return .succeeded
    }
}

/// Lets the app "come back" by hand, so a run waiting on the foreground really suspends.
@MainActor
private final class HandGate: AgentForegroundGate {
    private var waiter: CheckedContinuation<Void, any Error>?
    private var isOpen = false
    func open() { isOpen = true; waiter?.resume(); waiter = nil }
    func close() { isOpen = false }
    func waitUntilReady(for reason: AgentPauseReason) async throws {
        if isOpen { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiter?.resume(throwing: CancellationError()); self?.waiter = nil }
        }
    }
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

private func turn(_ blocks: [ContentBlock], _ stop: StopReason) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop,
                    usage: TokenUsage(input: 10, output: 5), servedModel: "claude-sonnet-5-5"))
}
private let done = turn([.text("Done.")], .endTurn)
private let fail: ScriptedBackend.Step = .failure(AgentError.http(status: 500, body: "server broke"))
private let write = turn([.toolUse(id: "w", name: "write_file",
                                   input: try? JSONValue.parse(#"{"name":"ContentView.swift","contents":"// v"}"#),
                                   rawInput: #"{"name":"ContentView.swift","contents":"// v"}"#)], .toolUse)
private let build = turn([.toolUse(id: "b", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")], .toolUse)
private let run = turn([.toolUse(id: "r", name: "run", input: try? JSONValue.parse("{}"), rawInput: "{}")], .toolUse)
private let t0 = Date(timeIntervalSince1970: 7_000)

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project
    let builder = FakeBuilder()
    let gate = HandGate()

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RetryTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
        // The app is in the foreground unless a test closes the gate.
        gate.open()
    }

    /// A chat whose backend plays `steps`; a second chat on the same project models a relaunch.
    func chat(_ steps: [ScriptedBackend.Step], onTurn: (@Sendable () -> Void)? = nil) -> (AgentChat, ScriptedBackend) {
        let scripted = ScriptedBackend(steps)
        return (AgentChat(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true },
                          backend: { _ in scripted }, clock: { t0 },
                          runApp: { _ in AgentAppRunReport(outcome: .running, ranForMs: 5, logTail: "", leftOpen: true) },
                          foregroundGate: gate), scripted)
    }
}

@MainActor @Suite struct AgentChatRetryTests {
    @Test func retryResendsTheIdenticalMessageListAndCompletesTheSameRequest() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([fail, write, build, done])
        let failed = try await chat.send("make it blue", model: "claude-sonnet-5-5")
        #expect(failed.outcome == "api_error")
        #expect(chat.canRetry)

        let summary = try await chat.retryFailed()

        #expect(backend.requests[1].messages == backend.requests[0].messages)
        #expect(backend.requests[1].system == backend.requests[0].system)
        #expect(summary.outcome == "succeeded" && summary.index == failed.index && summary.prompt == "make it blue")
        #expect(chat.thread?.requests.count == 1)
        // No new user bubble: the prompt is in the thread once.
        let promptMessages = chat.thread?.messages.filter { message in
            message.content.contains { if case .text(let text) = $0 { text.contains("make it blue") } else { false } }
        }
        #expect(promptMessages?.count == 1)
        #expect(!chat.canRetry)
    }

    @Test func retryAfterACompletedToolTurnDoesNotRunTheToolAgain() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([write, fail, build, done])
        let failed = try await chat.send("go", model: "claude-sonnet-5-5")
        #expect(failed.outcome == "api_error")
        let writesBefore = failed.log.filter { if case .fileWritten = $0.kind { true } else { false } }.count
        #expect(writesBefore == 1)

        let summary = try await chat.retryFailed()

        // The retried call carries the first turn's tool call and its result, and nothing was written twice.
        #expect(backend.requests[2].messages == backend.requests[1].messages)
        #expect(backend.requests[2].messages.count == 3)
        let writes = summary.log.filter { if case .fileWritten = $0.kind { true } else { false } }.count
        #expect(writes == 1)
        #expect(summary.outcome == "succeeded")
    }

    @Test func countersKeepAccumulatingAcrossTheFailure() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([write, fail, build, done])
        let failed = try await chat.send("go", model: "claude-sonnet-5-5")
        // The failed call produced no usage; only the write turn did.
        #expect(failed.usage.input == 10)

        let summary = try await chat.retryFailed()

        // write turn + build turn + closing turn: the failed attempt is not counted twice or at all.
        #expect(summary.usage.input == 30 && summary.usage.output == 15)
        let turnNumbers = summary.log.compactMap { entry -> Int? in
            if case .turnUsage(let n, _, _) = entry.kind { n } else { nil }
        }
        #expect(turnNumbers == [1, 2, 3])
        #expect(chat.currentRunner?.builds == 1)
    }

    @Test func aRetryThatFailsAgainOffersRetryAgain() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([fail, fail, write, build, done])
        try await chat.send("x", model: "claude-sonnet-5-5")
        let second = try await chat.retryFailed()
        #expect(second.outcome == "api_error" && second.index == 0)
        #expect(chat.canRetry && chat.thread?.requests.count == 1)

        let third = try await chat.retryFailed()
        #expect(third.outcome == "succeeded")
        #expect(backend.requests.count == 5)
    }

    @Test func retrySurvivesARelaunch() async throws {
        let rig = try Rig()
        let (first, firstBackend) = rig.chat([write, fail])
        try await first.send("go", model: "claude-sonnet-5-5")

        let (reloaded, backend) = rig.chat([build, done])
        try reloaded.load()
        #expect(reloaded.canRetry)
        let summary = try await reloaded.retryFailed()

        #expect(backend.requests[0].messages == firstBackend.requests[1].messages)
        #expect(summary.outcome == "succeeded" && summary.index == 0)
        #expect(summary.usage.input == 30)
        #expect(reloaded.thread?.requests.count == 1)
    }

    @Test func retryIsRefusedOnceAnotherMessageWasSent() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([fail, write, build, done])
        try await chat.send("first", model: "claude-sonnet-5-5")
        try await chat.send("second", model: "claude-sonnet-5-5")

        #expect(!chat.canRetry)
        await #expect(throws: AgentChatError.noFailedRequest) { try await chat.retryFailed() }
        #expect(chat.thread?.failedRequest == nil)
    }

    @Test func retryIsOnlyOfferedForTheLatestRequestAfterReload() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([fail, write, build, done])
        try await chat.send("first", model: "claude-sonnet-5-5")
        try await chat.send("second", model: "claude-sonnet-5-5")

        let (reloaded, _) = rig.chat([])
        try reloaded.load()
        #expect(!reloaded.canRetry)
    }

    @Test func aSuccessfulRequestIsNotRetryable() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([write, build, done])
        try await chat.send("fine", model: "claude-sonnet-5-5")
        #expect(!chat.canRetry)
        await #expect(throws: AgentChatError.noFailedRequest) { try await chat.retryFailed() }
    }

    @Test func retryIsRefusedWhileARequestRuns() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([fail, .hang])
        try await chat.send("x", model: "claude-sonnet-5-5")
        let running = Task { try await chat.retryFailed() }
        while !chat.isRunning { await Task.yield() }

        #expect(!chat.canRetry)
        await #expect(throws: AgentChatError.busy) { try await chat.retryFailed() }
        chat.cancel()
        _ = try? await running.value
    }

    @Test func undoGivesUpTheFailedRequest() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([fail])
        try await chat.send("x", model: "claude-sonnet-5-5")
        #expect(chat.canRetry)
        try chat.undo()
        #expect(!chat.canRetry)
    }

    // MARK: Stopped in the background

    @Test func aBackgroundStopDuringTheApiCallOffersRetryWithTheSameMessages() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([write, .hang, build, done])
        let sending = Task { try await chat.send("go", model: "claude-sonnet-5-5") }
        try await settle { backend.requests.count == 2 }
        chat.cancel(reason: .backgroundExpired)
        let stopped = try await sending.value

        #expect(stopped.outcome == "cancelled" && stopped.log.contains { $0.kind == .stoppedInBackground })
        #expect(chat.canRetry)
        let summary = try await chat.retryFailed()
        #expect(backend.requests[2].messages == backend.requests[1].messages)
        #expect(summary.outcome == "succeeded" && summary.index == 0 && chat.thread?.requests.count == 1)
        // write turn, build turn and the closing turn; the cancelled call is not counted.
        #expect(summary.usage.input == 30)
    }

    @Test func aBackgroundStopMidToolsOffersRetryWithoutRunningTheBuildAgain() async throws {
        let rig = try Rig()
        rig.builder.holdNextBuild()
        let (chat, backend) = rig.chat([write, build, done])
        let sending = Task { try await chat.send("go", model: "claude-sonnet-5-5") }
        try await settle { rig.builder.isHolding }
        chat.cancel(reason: .backgroundExpired)
        rig.builder.release()
        let stopped = try await sending.value

        #expect(stopped.outcome == "cancelled")
        #expect(chat.canRetry)
        let summary = try await chat.retryFailed()
        #expect(rig.builder.buildCount == 1)
        #expect(backend.requests.count == 3 && summary.outcome == "succeeded" && summary.index == 0)
    }

    @Test func aBackgroundStopOnAReloadedPauseOffersRetry() async throws {
        let rig = try Rig()
        rig.gate.close()
        let (first, firstBackend) = rig.chat([write, build, run])
        let sending = Task { try await first.send("go", model: "claude-sonnet-5-5") }
        try await settle { first.pausedFor != nil }
        let saved = try Data(contentsOf: AgentChat.threadURL(store: rig.store, projectID: rig.project.id))
        first.cancel()
        _ = try await sending.value
        // The app was killed while paused: the thread is the file as it was, then the system's expiry closes it.
        try saved.write(to: AgentChat.threadURL(store: rig.store, projectID: rig.project.id))

        let (reloaded, backend) = rig.chat([done])
        try reloaded.load()
        #expect(reloaded.pendingPause != nil && !reloaded.canRetry)
        reloaded.cancel(reason: .backgroundExpired)

        #expect(reloaded.canRetry)
        #expect(reloaded.thread?.requests.last?.outcome == "cancelled")
        rig.gate.open()
        let summary = try await reloaded.retryFailed()
        #expect(summary.outcome == "succeeded" && summary.index == 0 && reloaded.thread?.requests.count == 1)
        #expect(backend.requests.count == 1 && rig.builder.buildCount == 1)
        #expect(firstBackend.requests.count == 3)

        // Reloaded again after the retry: nothing left to retry.
        let (again, _) = rig.chat([])
        try again.load()
        #expect(!again.canRetry)
    }

    @Test func aCancelTheUserChoseOffersNoRetry() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([write, .hang])
        let sending = Task { try await chat.send("go", model: "claude-sonnet-5-5") }
        try await settle { backend.requests.count == 2 }
        chat.cancel()
        let stopped = try await sending.value

        #expect(stopped.outcome == "cancelled" && !chat.canRetry)
        #expect(chat.thread?.failedRequest == nil)
    }

    @Test func aUserCancelOnAReloadedPauseOffersNoRetry() async throws {
        let rig = try Rig()
        rig.gate.close()
        let (first, _) = rig.chat([write, build, run])
        let sending = Task { try await first.send("go", model: "claude-sonnet-5-5") }
        try await settle { first.pausedFor != nil }
        let saved = try Data(contentsOf: AgentChat.threadURL(store: rig.store, projectID: rig.project.id))
        first.cancel()
        _ = try await sending.value
        try saved.write(to: AgentChat.threadURL(store: rig.store, projectID: rig.project.id))

        let (reloaded, _) = rig.chat([])
        try reloaded.load()
        reloaded.cancel()
        #expect(!reloaded.canRetry && reloaded.thread?.requests.last?.outcome == "cancelled")
    }
}
