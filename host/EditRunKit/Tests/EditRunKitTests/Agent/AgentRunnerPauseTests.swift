import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    var duration: (() -> Void)?
    func build(projectID: UUID) async -> AgentBuildResult { duration?(); return .succeeded }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(by seconds: Double) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// A gate that is always open, but lets the test look at the runner while it is "waiting".
@MainActor
private final class FakeGate: AgentForegroundGate {
    private(set) var reasons: [AgentPauseReason] = []
    /// What `wasAway` answers: whether the app left the foreground during the failed model call.
    var away = false
    var onWait: (() -> Void)?
    func wasAway(since: Date) -> Bool { away }
    func waitUntilReady(for reason: AgentPauseReason) async throws {
        reasons.append(reason)
        onWait?()
        try Task.checkCancellation()
    }
}

@MainActor
private final class RunProbe {
    private(set) var requests: [AgentAppRunRequest] = []
    var advance: (() -> Void)?
    var report = AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready")
    var handler: AgentRunHandler {
        { [self] request in
            requests.append(request)
            advance?()
            return report
        }
    }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func run(_ id: String) -> ContentBlock { call(id, "run", "{}") }
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private struct Fixture {
    let runner: AgentRunner
    let backend: ScriptedBackend
    let gate: FakeGate
    let probe: RunProbe
    let clock: FakeClock
    let checkpoints: Checkpoints
}

@MainActor
private final class Checkpoints {
    var pausedPoints: [AgentPause] = []
    var pausedMessages: [[AgentMessage]] = []
}

@MainActor
private func makeFixture(_ steps: [ScriptedBackend.Step], buildSeconds: Double = 0) throws -> Fixture {
    let clock = FakeClock()
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("PauseTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let builder = FakeBuilder()
    builder.duration = { clock.advance(by: buildSeconds) }
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true })
    let gate = FakeGate()
    let probe = RunProbe()
    let checkpoints = Checkpoints()
    var runnerRef: AgentRunner?
    let runner = AgentRunner(
        backend: backend, executor: executor, model: .opus, clock: { clock.now },
        onCheckpoint: { messages in
            guard let runnerRef, case .paused = runnerRef.phase, let point = runnerRef.pausePoint else { return }
            checkpoints.pausedPoints.append(point)
            checkpoints.pausedMessages.append(messages)
        },
        runApp: probe.handler, foregroundGate: gate)
    runnerRef = runner
    return Fixture(runner: runner, backend: backend, gate: gate, probe: probe, clock: clock, checkpoints: checkpoints)
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerPauseTests {
    @Test func aRunWaitsForTheGateBeforeTheHandlerAndCheckpointsItsPartialResults() async throws {
        let f = try makeFixture([tools(write("w"), build("b"), run("r")), done])
        var phaseAtWait: AgentRunner.Phase?
        var handlerCallsAtWait = -1
        var backendRequestsAtWait = -1
        f.gate.onWait = {
            phaseAtWait = f.runner.phase
            handlerCallsAtWait = f.probe.requests.count
            backendRequestsAtWait = f.backend.requests.count
        }
        await f.runner.run(prompt: "x")

        #expect(phaseAtWait == .paused(.run))
        #expect(handlerCallsAtWait == 0)
        #expect(backendRequestsAtWait == 1)
        #expect(f.gate.reasons == [.run])
        #expect(f.probe.requests == [AgentAppRunRequest(seconds: 5, isFinal: false)])
        // The checkpoint taken for the pause carries the results gathered before `run`, for a reload to resume from.
        let point = try #require(f.checkpoints.pausedPoints.first)
        guard case .run(let id, let partial) = point else { Issue.record("not a run pause: \(point)"); return }
        #expect(id == "r")
        #expect(partial.map(\.toolUseID) == ["w", "b"])
        #expect(f.checkpoints.pausedMessages.first?.last?.role == .assistant)
    }

    @Test func timeSpentPausedCountsTowardNeitherWallTimeNorTurnsNorRunningTime() async throws {
        let f = try makeFixture([tools(write("w"), build("b"), run("r")), done], buildSeconds: 2)
        f.gate.onWait = { f.clock.advance(by: 600) }
        f.probe.advance = { f.clock.advance(by: 5) }
        await f.runner.run(prompt: "x")

        #expect(f.runner.turns == 2)
        #expect(f.runner.wallTimeSeconds == 2)
        // The handler's own 5 s is counted once, as running time; the pause is not added to it.
        #expect(f.runner.progress.runningSeconds == 5)
    }

    @Test func theFinalCheckWaitsOnTheGateToo() async throws {
        let f = try makeFixture([tools(write("w"), build("b")), done], buildSeconds: 2)
        f.probe.report = AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready", leftOpen: true)
        var phaseAtWait: AgentRunner.Phase?
        f.gate.onWait = { phaseAtWait = f.runner.phase; f.clock.advance(by: 600) }
        await f.runner.run(prompt: "x")

        #expect(phaseAtWait == .paused(.finalCheck))
        #expect(f.gate.reasons == [.finalCheck])
        #expect(f.probe.requests == [AgentAppRunRequest(seconds: 5, isFinal: true)])
        #expect(f.checkpoints.pausedPoints == [.finalCheck])
        #expect(f.checkpoints.pausedMessages.first?.last?.role == .assistant)
        #expect(f.runner.turns == 2)
        #expect(f.runner.wallTimeSeconds == 2)
        #expect(f.runner.outcome == .succeeded(launched: true))
    }

    @Test func cancellingWhileWaitingEndsCancelledAndLeavesAValidThread() async throws {
        let f = try makeFixture([tools(write("w"), build("b"), run("r")), done])
        f.gate.onWait = { f.runner.cancel() }
        await f.runner.run(prompt: "x")

        #expect(f.runner.outcome == .cancelled)
        #expect(f.probe.requests.isEmpty)
        let answers = results(f.runner.messages.last)
        #expect(answers.map(\.id) == ["w", "b", "r"])
        #expect(answers[2].text == AgentRunner.notRun)
        #expect(!answers[0].isError && !answers[1].isError)
        let thread = AgentThread(model: "m", messages: f.runner.messages)
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)) == thread)
    }

    // MARK: Network failures while the app was away

    private static let timedOut = AgentError.network("The request timed out. (URLError -1001)", code: URLError.timedOut.rawValue)

    @Test func aNetworkFailureWhileTheAppWasAwayPausesForTheForegroundAndThenRetriesTheTurn() async throws {
        let f = try makeFixture([.failure(Self.timedOut), tools(write("w"), build("b")), done])
        f.gate.away = true
        let phases = Box<[AgentRunner.Phase]>([])
        f.gate.onWait = { [runner = f.runner] in phases.mutate { $0.append(runner.phase) } }
        await f.runner.run(prompt: "p")

        #expect(f.gate.reasons.first == .network)
        #expect(phases.value.first == .paused(.network))
        #expect(f.backend.requests.count == 3)
        #expect(f.backend.requests[0].messages == f.backend.requests[1].messages)
        guard case .succeeded? = f.runner.outcome else { Issue.record("got \(String(describing: f.runner.outcome))"); return }
        // The failed call is not a turn.
        #expect(f.runner.turns == 2)
        #expect(f.runner.log.contains { if case .pausedForNetwork = $0.kind { true } else { false } })
    }

    @Test func aNetworkFailureWhileTheAppStayedOpenIsAnApiErrorWithTheCode() async throws {
        let f = try makeFixture([.failure(Self.timedOut)])
        await f.runner.run(prompt: "p")
        guard case .apiError(let message)? = f.runner.outcome else { Issue.record("got \(String(describing: f.runner.outcome))"); return }
        #expect(message.contains("-1001"))
        #expect(f.gate.reasons.isEmpty)
    }

    @Test func repeatedFailuresAfterReturningStopPausingInsteadOfLooping() async throws {
        let f = try makeFixture(Array(repeating: .failure(Self.timedOut), count: 10))
        f.gate.away = true
        await f.runner.run(prompt: "p")
        guard case .apiError? = f.runner.outcome else { Issue.record("got \(String(describing: f.runner.outcome))"); return }
        #expect(f.gate.reasons.count == AgentRunner.maxNetworkPauses)
        #expect(f.backend.requests.count == AgentRunner.maxNetworkPauses + 1)
    }

    @Test func aNonNetworkErrorNeverPauses() async throws {
        let f = try makeFixture([.failure(AgentError.overloaded)])
        f.gate.away = true
        await f.runner.run(prompt: "p")
        #expect(f.gate.reasons.isEmpty)
    }
}
