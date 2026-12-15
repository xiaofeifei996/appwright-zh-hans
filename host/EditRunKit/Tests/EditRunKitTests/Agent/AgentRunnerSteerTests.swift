import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

/// Suspends inside `build` until the test releases it; the build doesn't see the run's cancellation.
private final class GatedBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgentBuildResult, Never>?
    var isWaiting: Bool { lock.withLock { continuation != nil } }
    func build(projectID: UUID) async -> AgentBuildResult {
        await withCheckedContinuation { c in lock.withLock { continuation = c } }
    }
    func release() {
        let c = lock.withLock { () -> CheckedContinuation<AgentBuildResult, Never>? in
            defer { continuation = nil }
            return continuation
        }
        c?.resume(returning: .succeeded)
    }
}

private final class OKBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

/// Runs `onRequest(n)` on the main actor as the backend is asked for its n-th turn, the way a user types mid-run.
private final class HookedBackend: AgentBackend, @unchecked Sendable {
    let inner: ScriptedBackend
    let onRequest: @MainActor @Sendable (Int) -> Void
    init(_ inner: ScriptedBackend, onRequest: @escaping @MainActor @Sendable (Int) -> Void) {
        self.inner = inner; self.onRequest = onRequest
    }
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        let number = inner.requests.count + 1
        await onRequest(number)
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func turn(_ stop: StopReason, _ content: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done = turn(.endTurn, [.text("Done.")])

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], builder: any AgentBuilding = OKBuilder(),
                        onRequest: @escaping @MainActor @Sendable (AgentRunner, Int) -> Void)
    throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("SteerTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let scripted = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true })
    let box = RunnerBox()
    let runner = AgentRunner(backend: HookedBackend(scripted) { n in if let r = box.runner { onRequest(r, n) } },
                             executor: executor, model: .opus, clock: { Date(timeIntervalSince1970: 1_000) })
    box.runner = runner
    return (runner, scripted)
}
@MainActor private final class RunnerBox { var runner: AgentRunner? }

private func texts(_ message: AgentMessage) -> [String] {
    message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerSteerTests {
    private static let frame = "The user added this while you were working:"

    @Test func aMessageQueuedDuringATurnJoinsTheNextToolResultsAsATrailingTextBlock() async throws {
        let (runner, backend) = try makeRunner([turn(.toolUse, [write("w1")]), done]) { runner, n in
            if n == 1 { runner.enqueue("make it blue") }
        }
        await runner.run(prompt: "p")
        let second = try #require(backend.requests.dropFirst().first)
        let delivered = try #require(second.messages.last)
        #expect(delivered.role == .user)
        guard case .toolResult(let id, _, _, _, _) = delivered.content.first else { Issue.record("no result first"); return }
        #expect(id == "w1")
        let steer = try #require(delivered.content.last)
        guard case .text(let text) = steer, delivered.content.count == 2 else { Issue.record("steer not the trailing text"); return }
        #expect(text.hasPrefix(Self.frame) && text.contains("make it blue"))
        #expect(runner.queued.isEmpty)
    }

    @Test func severalQueuedMessagesAreJoinedInSendOrderAndLoggedOnceAfterTheRoundsToolRows() async throws {
        let (runner, backend) = try makeRunner([turn(.toolUse, [write("w1")]), done]) { runner, n in
            if n == 1 { runner.enqueue("first"); runner.enqueue("second") }
        }
        await runner.run(prompt: "p")
        let text = try #require(backend.requests[1].messages.last.flatMap(texts)?.first)
        let first = try #require(text.range(of: "first")), second = try #require(text.range(of: "second"))
        #expect(first.lowerBound < second.lowerBound)
        let added = runner.log.enumerated().filter { if case .userAdded = $0.element.kind { true } else { false } }
        #expect(added.count == 1)
        guard case .userAdded(let logged) = added[0].element.kind else { return }
        #expect(logged.contains("first") && logged.contains("second"))
        let written = try #require(runner.log.firstIndex { if case .fileWritten = $0.kind { true } else { false } })
        #expect(added[0].offset > written)
    }

    @Test func aWithdrawnMessageIsNeverDelivered() async throws {
        let (runner, backend) = try makeRunner([turn(.toolUse, [write("w1")]), done]) { runner, n in
            guard n == 1, let id = runner.enqueue("never") else { return }
            runner.enqueue("kept")
            runner.withdraw(id)
        }
        await runner.run(prompt: "p")
        let text = try #require(backend.requests[1].messages.last.flatMap(texts)?.first)
        #expect(text.contains("kept") && !text.contains("never"))
    }

    @Test func enqueueIsRefusedBeforeTheRunWhileAskingAndAfterItEnds() async throws {
        let (runner, _) = try makeRunner([done]) { _, _ in }
        #expect(runner.enqueue("early") == nil, "idle")
        await runner.run(prompt: "p")
        #expect(runner.enqueue("late") == nil, "finished")
        #expect(runner.queued.isEmpty)
    }

    @Test func blankMessagesAreRefused() async throws {
        let (runner, _) = try makeRunner([turn(.toolUse, [write("w1")]), done]) { runner, n in
            if n == 1 { #expect(runner.enqueue("  \n ") == nil) }
        }
        await runner.run(prompt: "p")
        #expect(runner.queued.isEmpty)
    }

    @Test func aMessageQueuedDuringTheFinalTurnStaysQueuedAndOutOfTheThread() async throws {
        let (runner, _) = try makeRunner([turn(.toolUse, [write("w1")]), done]) { runner, n in
            if n == 2 { runner.enqueue("too late") }
        }
        await runner.run(prompt: "p")
        #expect(runner.queued.map(\.text) == ["too late"])
        #expect(!runner.messages.contains { texts($0).contains { $0.contains("too late") } })
        #expect(!runner.log.contains { if case .userAdded = $0.kind { true } else { false } })
    }

    @Test func cancellingLeavesTheQueueForTheSessionAndItIsNotAbsorbedIntoTheThread() async throws {
        let (runner, _) = try makeRunner([turn(.toolUse, [write("w1")]), .hang]) { runner, n in
            if n == 2 { runner.enqueue("held") }
        }
        let task = Task { await runner.run(prompt: "p") }
        while runner.queued.isEmpty { await Task.yield() }
        runner.cancel()
        await task.value
        #expect(runner.phase == .finished(.cancelled))
        #expect(runner.queued.map(\.text) == ["held"])
        #expect(!runner.messages.contains { texts($0).contains { $0.contains("held") } })
    }

    @Test func cancellingDuringTheLastToolOfARoundDeliversNothingAndKeepsTheTextQueued() async throws {
        let gate = GatedBuilder()
        let (runner, _) = try makeRunner([turn(.toolUse, [call("b1", "build", "{}")]), done], builder: gate) { _, _ in }
        let task = Task { await runner.run(prompt: "p") }
        while !gate.isWaiting { await Task.yield() }
        runner.enqueue("typed during the build")
        runner.cancel()
        gate.release()
        await task.value
        #expect(runner.phase == .finished(.cancelled))
        #expect(runner.queued.map(\.text) == ["typed during the build"], "still queued, so the chat can hand it back")
        #expect(!runner.messages.contains { texts($0).contains { $0.contains("typed during the build") } })
        #expect(!runner.log.contains { if case .userAdded = $0.kind { true } else { false } })
    }
}
