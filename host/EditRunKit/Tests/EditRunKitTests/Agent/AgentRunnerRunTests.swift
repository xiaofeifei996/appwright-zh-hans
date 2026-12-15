import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    /// Work a build takes, in fake seconds.
    var duration: (() -> Void)?
    func build(projectID: UUID) async -> AgentBuildResult { duration?(); return .succeeded }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(by seconds: Double) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// The host's run handler, scripted: hands out reports in order and records what it was asked.
@MainActor
private final class RunProbe {
    var reports: [AgentAppRunReport]
    private(set) var requests: [AgentAppRunRequest] = []
    var advance: (() -> Void)?
    var throwsCancellation = false
    /// How many next calls throw "no build of this request" (a resumed request in a new process).
    var noBuildThrows = 0
    init(_ reports: [AgentAppRunReport]) { self.reports = reports }
    var handler: AgentRunHandler {
        { [self] request in
            requests.append(request)
            advance?()
            if throwsCancellation { throw CancellationError() }
            if noBuildThrows > 0 { noBuildThrows -= 1; throw AgentAppRunError.noRequestBuild }
            return reports.isEmpty ? AgentAppRunReport(outcome: .running, ranForMs: 5000) : reports.removeFirst()
        }
    }
}

private let healthy = AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready")
private func healthy(leftOpen: Bool) -> AgentAppRunReport {
    AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready", leftOpen: leftOpen)
}
private let crashed = AgentAppRunReport(
    outcome: .crashed, ranForMs: 300,
    crash: GuestCrashSummary(kind: .signal, signal: 5, name: "SIGTRAP", reason: "Fatal error: Unexpectedly found nil",
                             frames: ["0 App 0x1 main + 4"]),
    logTail: "booting")

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func run(_ id: String, _ json: String = "{}") -> ContentBlock { call(id, "run", json) }
private func ask(_ id: String) -> ContentBlock {
    call(id, "ask_user", #"{"questions":[{"id":"q1","question":"Q?","options":["A","B"],"allow_text":true}]}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], probe: RunProbe?, clock: FakeClock = FakeClock(),
                        caps: AgentRunner.Caps = .init(), askUser: AgentQuestionHandler? = nil,
                        buildSeconds: Double = 0)
    throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RunTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let builder = FakeBuilder()
    builder.duration = { clock.advance(by: buildSeconds) }
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true })
    let runner = AgentRunner(backend: backend, executor: executor, model: .opus, caps: caps,
                             clock: { clock.now }, askUser: askUser, runApp: probe?.handler)
    return (runner, backend)
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}
private func lastUserText(_ request: ScriptedBackend.Request) -> String {
    request.messages.last?.content.compactMap { block -> String? in
        if case .text(let text) = block { text } else { nil }
    }.joined() ?? ""
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerRunToolTests {
    @Test func runBeforeAnyBuildSaysBuildFirstAndNeverCallsTheHandler() async throws {
        let probe = RunProbe([])
        let (runner, backend) = try makeRunner([tools(run("r1")), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result.isError)
        #expect(result.text == AgentAppRunResultText.buildFirst)
        #expect(probe.requests.isEmpty)
    }

    @Test func runAfterAnEditSinceTheBuildSaysBuildFirst() async throws {
        let probe = RunProbe([])
        let (runner, backend) = try makeRunner(
            [tools(write("w"), build("b")), tools(write("w2")), tools(run("r1")), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[3].messages.last).first)
        #expect(result.text == AgentAppRunResultText.buildFirst)
        #expect(probe.requests.isEmpty)
    }

    @Test func runWithoutAHandlerReportsUnavailable() async throws {
        let (runner, backend) = try makeRunner([tools(write("w"), build("b")), tools(run("r1")), done], probe: nil)
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[2].messages.last).first)
        #expect(result.text.contains("outcome: unavailable"))
        #expect(result.text.contains(AgentAppRunResultText.unavailableHere))
    }

    @Test func runInTheSameTurnAsWriteAndBuildRunsAfterThem() async throws {
        let probe = RunProbe([healthy])
        let (runner, backend) = try makeRunner([tools(write("w"), build("b"), run("r", #"{"seconds":7}"#)), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests.first == AgentAppRunRequest(seconds: 7, isFinal: false))
        let rows = results(backend.requests[1].messages.last)
        #expect(rows.map(\.id) == ["w", "b", "r"])
        #expect(rows[2].text.hasPrefix("outcome: running"))
    }

    @Test func theSixthRunGetsTheCapErrorAndTheHandlerIsNotCalled() async throws {
        let probe = RunProbe([])
        let steps = [tools(write("w"), build("b"))] + (1...6).map { tools(run("r\($0)")) } + [done]
        let (runner, backend) = try makeRunner(steps, probe: probe)
        await runner.run(prompt: "x")
        let sixth = try #require(results(backend.requests[7].messages.last).first)
        #expect(sixth.isError)
        #expect(sixth.text == AgentAppRunResultText.capReached(5))
        #expect(probe.requests.count == 5)
    }

    @Test func askUserTogetherWithRunGetsTheAloneErrorAndTheRunStillRuns() async throws {
        let probe = RunProbe([healthy])
        let (runner, backend) = try makeRunner(
            [tools(write("w"), build("b")), tools(ask("a"), run("r")), done], probe: probe,
            askUser: { _ in [] })
        await runner.run(prompt: "x")
        let rows = results(backend.requests[2].messages.last)
        #expect(rows.first { $0.id == "a" }?.text == AgentRunner.askNotAlone)
        #expect(rows.first { $0.id == "r" }?.text.hasPrefix("outcome: running") == true)
        #expect(probe.requests.count == 1)
    }

    @Test func eachOutcomeProducesItsResultText() async throws {
        let launchFailed = AgentAppRunReport(outcome: .launchFailed, detail: "first scene timed out")
        let stopped = AgentAppRunReport(outcome: .stoppedByUser, ranForMs: 1200)
        let unavailable = AgentAppRunReport(outcome: .unavailable, detail: "No signing certificate.")
        #expect(AgentAppRunResultText.text(healthy) == "outcome: running\nranForMs: 5000\nlog (last 40 lines):\nready")
        let crash = AgentAppRunResultText.text(crashed)
        #expect(crash.contains("outcome: crashed"))
        #expect(crash.contains("reason: Fatal error: Unexpectedly found nil (SIGTRAP)"))
        #expect(crash.contains("frames:\n0 App 0x1 main + 4"))
        #expect(crash.hasSuffix("booting"))
        #expect(AgentAppRunResultText.text(launchFailed).contains("outcome: launch_failed\nranForMs: 0\nreason: first scene timed out"))
        #expect(AgentAppRunResultText.text(launchFailed).hasSuffix("(no output)"))
        #expect(AgentAppRunResultText.text(stopped).contains("outcome: stopped_by_user"))
        #expect(AgentAppRunResultText.text(unavailable).contains("reason: No signing certificate."))
    }

    @Test func aCheckTheUserStoppedTellsTheAgentTheUserStoppedIt() async throws {
        let probe = RunProbe([AgentAppRunReport(outcome: .stoppedByUser, ranForMs: 1200)])
        let (runner, backend) = try makeRunner([tools(write("w"), build("b"), run("r")), done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first { $0.id == "r" })
        #expect(result.text.hasPrefix("outcome: stopped_by_user"))
        #expect(result.text.contains("reason: \(AgentAppRunResultText.userStopped)"))
        #expect(!result.isError)
        let row = AgentLogPresentation.rows(from: runner.log, phase: .idle).first { $0.title.contains("stopped") }
        #expect(row?.title == "You stopped the check")
    }

    @Test func aRunsHandlerTimeIsLeftOutOfWallTime() async throws {
        let clock = FakeClock()
        let probe = RunProbe([healthy])
        probe.advance = { clock.advance(by: 30) }
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done, done], probe: probe, clock: clock)
        await runner.run(prompt: "x")
        #expect(runner.wallTimeSeconds == 0)
    }

    @Test func aResumedRequestCountsItsWorkOnceNotMinusTheRunTimeItAlreadyLeftOut() async throws {
        // Request, first process: 30 s inside the run handler (left out of the wall time), then it parks on a question.
        let first = FakeClock()
        let firstProbe = RunProbe([healthy])
        firstProbe.advance = { first.advance(by: 30) }
        let (before, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done, done], probe: firstProbe, clock: first)
        await before.run(prompt: "x")
        let saved = before.progress
        #expect(saved.runningSeconds == 30)
        #expect(saved.wallTimeSeconds == 0)

        // Reload and answer: the new process spends 50 s building, which is real work.
        let second = FakeClock()
        let (after, _) = try makeRunner([tools(write("w2"), build("b2")), done], probe: nil, clock: second, buildSeconds: 50)
        await after.run(resuming: [AgentMessage(role: .user, content: [.text("x")])], progress: saved, prompt: "x")
        #expect(after.wallTimeSeconds == 50)
        #expect(after.progress.runningSeconds == 30)
    }

    @Test func runningTimeCarriedAcrossSeveralResumesAddsUp() async throws {
        let clock = FakeClock()
        let probe = RunProbe([healthy])
        probe.advance = { clock.advance(by: 12) }
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done, done], probe: probe, clock: clock)
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("x")])],
                         progress: .init(runs: 1, runningSeconds: 30), prompt: "x")
        #expect(runner.progress.runningSeconds == 42)
    }

    @Test func cancellingInsideTheHandlerEndsCancelledWithANotRunResultAndAValidThread() async throws {
        let probe = RunProbe([])
        probe.throwsCancellation = true
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r"))], probe: probe)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .cancelled)
        let last = try #require(runner.messages.last)
        #expect(results(last).first?.text == AgentRunner.notRun)
        let thread = AgentThread(model: "m", messages: runner.messages)
        let decoded = try AgentThreadCodec.decode(AgentThreadCodec.encode(thread))
        #expect(decoded.messages == runner.messages)
    }

    @Test func runWithNoBuildOfThisRequestSaysBuildFirstAndIsNotCounted() async throws {
        // A resumed request in a new process: the thread says it built, but this process has no build to run.
        let probe = RunProbe([healthy])
        probe.noBuildThrows = 1
        let (runner, backend) = try makeRunner([tools(run("r1")), done, done], probe: probe)
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("x")])],
                         progress: .init(builds: 1, lastBuildSucceeded: true), prompt: "x")
        let result = try #require(results(backend.requests[1].messages.last).first)
        #expect(result.isError)
        #expect(result.text == AgentAppRunResultText.buildFirst)
        #expect(runner.runs == 0)
        #expect(!runner.log.contains { if case .ranApp = $0.kind { true } else { false } })
    }

    @Test func aFinalCheckWithNoBuildOfThisRequestAsksForABuildThenChecksTheNewOne() async throws {
        let probe = RunProbe([healthy(leftOpen: true)])
        probe.noBuildThrows = 1
        let (runner, backend) = try makeRunner([done, tools(build("b")), done], probe: probe)
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("x")])],
                         progress: .init(builds: 1, lastBuildSucceeded: true), prompt: "x")
        #expect(lastUserText(backend.requests[1]) == AgentAppRunResultText.buildFirst)
        #expect(probe.requests.map(\.isFinal) == [true, true])
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .leftOpen)
    }

    @Test func aRunWithNoBuildThatTheAgentIgnoresEndsWithoutABuild() async throws {
        let probe = RunProbe([])
        probe.noBuildThrows = 5
        let (runner, _) = try makeRunner([done, done, done], probe: probe)
        await runner.run(resuming: [AgentMessage(role: .user, content: [.text("x")])],
                         progress: .init(builds: 1, lastBuildSucceeded: true), prompt: "x")
        #expect(runner.outcome == .endedWithoutBuild)
    }

    @Test func aRunIsLoggedAndKeptInTheRecordSummaries() async throws {
        let probe = RunProbe([crashed])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done, done], probe: probe)
        await runner.run(prompt: "x")
        #expect(runner.log.contains { $0.kind == .ranApp(outcome: .crashed, ranForMs: 300, final: false) })
        #expect(runner.makeRecord().runs?.first == AgentAppRunSummary(outcome: .crashed, ranForMs: 300, isFinal: false))
    }
}

@MainActor @Suite struct AgentRunnerFinalCheckTests {
    @Test func endingAfterABuildWithoutRunningMakesOneFinalCheck() async throws {
        let probe = RunProbe([healthy(leftOpen: true)])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests == [AgentAppRunRequest(seconds: 5, isFinal: true)])
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .leftOpen)
        #expect(runner.log.contains { $0.kind == .ranApp(outcome: .running, ranForMs: 5000, final: true) })
    }

    @Test func aHealthyAgentRunCountsAsTheCheckAndTheSessionStillLaunchesOnce() async throws {
        let probe = RunProbe([healthy])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests == [AgentAppRunRequest(seconds: 5, isFinal: false)])
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .needed)
    }

    @Test func aHealthyFinalCheckThatWasDismissedLeavesNoLaunch() async throws {
        let probe = RunProbe([healthy(leftOpen: false)])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .succeeded(launched: false))
        #expect(runner.endLaunch == .none)
    }

    @Test func aFinalCheckCrashContinuesTheRequestAndAFixedRebuildGetsAHealthyCheck() async throws {
        let probe = RunProbe([crashed, healthy(leftOpen: true)])
        let (runner, backend) = try makeRunner(
            [tools(write("w"), build("b")), done, tools(write("w2"), build("b2")), done], probe: probe)
        await runner.run(prompt: "x")
        let continued = lastUserText(backend.requests[2])
        #expect(continued.hasPrefix("Final check (you ended without running the app):"))
        #expect(continued.contains("Fatal error: Unexpectedly found nil"))
        #expect(continued.contains("booting"))
        #expect(probe.requests == [AgentAppRunRequest(seconds: 5, isFinal: true), AgentAppRunRequest(seconds: 5, isFinal: true)])
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .leftOpen)
    }

    @Test func aFinalCheckCrashThatIsNotFixedEndsAfterTheOneContinueMessage() async throws {
        // The agent ignores the "Final check" message and ends again: no second nudge, no launch.
        let probe = RunProbe([crashed])
        let (runner, backend) = try makeRunner([tools(write("w"), build("b")), done, done], probe: probe)
        await runner.run(prompt: "x")
        let userTexts = runner.messages.filter { $0.role == .user }.flatMap(\.content).compactMap { block -> String? in
            if case .text(let text) = block { text } else { nil }
        }
        #expect(userTexts.filter { $0.contains("crashed") || $0.hasPrefix("Final check") }.count == 1)
        #expect(backend.requests.count == 3)
        #expect(runner.outcome == .succeeded(launched: false))
        #expect(runner.endLaunch == .none)
    }

    @Test func aStoppedByUserFinalCheckEndsWithoutALaunch() async throws {
        let probe = RunProbe([AgentAppRunReport(outcome: .stoppedByUser, ranForMs: 800)])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .succeeded(launched: false))
        #expect(runner.endLaunch == .none)
    }

    @Test func anUnavailableFinalCheckFallsBackToTheSessionLaunch() async throws {
        let probe = RunProbe([AgentAppRunReport(outcome: .unavailable, detail: "no certificate")])
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .needed)
    }

    @Test func withoutAHandlerTheOutcomeIsTodays() async throws {
        let (runner, _) = try makeRunner([tools(write("w"), build("b")), done], probe: nil)
        await runner.run(prompt: "x")
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.endLaunch == .needed)
    }

    @Test func atTheRunCapNoFinalCheckIsMade() async throws {
        let probe = RunProbe([healthy, healthy, healthy, healthy, healthy])
        let steps = [tools(write("w"), build("b"))] + (1...5).map { tools(run("r\($0)")) } + [done]
        let (runner, _) = try makeRunner(steps, probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests.count == 5)
        #expect(probe.requests.allSatisfy { !$0.isFinal })
        #expect(runner.endLaunch == .needed)
    }

    @Test func endingAfterACrashedRunNudgesOnceThenFinishesWithoutALaunch() async throws {
        let probe = RunProbe([crashed])
        let (runner, backend) = try makeRunner([tools(write("w"), build("b")), tools(run("r")), done, done], probe: probe)
        await runner.run(prompt: "x")
        let nudge = lastUserText(backend.requests[3])
        #expect(nudge.hasPrefix("The app crashed on your last run and you haven't fixed it:"))
        #expect(nudge.contains("Fatal error"))
        #expect(backend.requests.count == 4)
        #expect(probe.requests.count == 1)
        #expect(runner.outcome == .succeeded(launched: false))
        #expect(runner.endLaunch == .none)
    }

    @Test func endingAfterAFixedRebuildOfACrashDoesNotNudge() async throws {
        let probe = RunProbe([crashed, healthy(leftOpen: true)])
        let (runner, backend) = try makeRunner(
            [tools(write("w"), build("b")), tools(run("r")), tools(write("w2"), build("b2")), done], probe: probe)
        await runner.run(prompt: "x")
        #expect(backend.requests.count == 4)
        #expect(probe.requests.map(\.isFinal) == [false, true])
        #expect(runner.endLaunch == .leftOpen)
    }

    @Test func progressCarriesRunCountsAndAnOldProgressStillDecodes() throws {
        var progress = AgentRunner.Progress()
        progress.runs = 2
        progress.lastRun = .crashed
        progress.runningSeconds = 12
        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONEncoder().encode(progress))
        #expect(decoded == progress)
        let old = try JSONEncoder().encode(AgentRunner.Progress())
        var object = try #require(try JSONSerialization.jsonObject(with: old) as? [String: Any])
        ["runs", "lastRun", "runningSeconds"].forEach { object[$0] = nil }
        let stripped = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AgentRunner.Progress.self, from: stripped).runs == 0)
    }
}
