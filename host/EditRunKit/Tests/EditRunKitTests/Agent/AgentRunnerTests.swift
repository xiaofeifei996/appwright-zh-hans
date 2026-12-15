import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [AgentBuildResult]
    private var count = 0
    init(_ results: [AgentBuildResult]) { self.results = results }
    var buildCount: Int { lock.lock(); defer { lock.unlock() }; return count }
    func build(projectID: UUID) async -> AgentBuildResult {
        lock.withLock {
            count += 1
            return results.isEmpty ? .succeeded : results.removeFirst()
        }
    }
}

/// A builder that suspends inside `build` until the test releases it.
private final class GatedBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgentBuildResult, Never>?
    private var finished = false
    private var cancelled = false
    /// True if `build` ever ran in a cancelled task.
    var sawCancellation: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return continuation != nil }
    var didFinish: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    func build(projectID: UUID) async -> AgentBuildResult {
        lock.withLock { if Task.isCancelled { cancelled = true } }
        let result = await withCheckedContinuation { c in lock.withLock { continuation = c } }
        lock.withLock { finished = true; if Task.isCancelled { cancelled = true } }
        return result
    }
    func release(_ result: AgentBuildResult) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(returning: result)
    }
}

private let compileError = Diagnostic(file: "ContentView.swift", line: 4, column: 9, severity: .error, message: "boom")

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ file: String = "ContentView.swift", _ body: String = "struct X {}") -> ContentBlock {
    let contents = JSONValue.string(body).serialized()
    return call(id, "write_file", #"{"name":"\#(file)","contents":\#(contents)}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }

private func turn(_ stop: StopReason, _ content: [ContentBlock], usage: TokenUsage = TokenUsage(),
                  model: String = "claude-opus-5-5") -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: usage, servedModel: model))
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step { turn(.toolUse, blocks) }
private let done: ScriptedBackend.Step = turn(.endTurn, [.text("Done.")])

private let fixedNow = Date(timeIntervalSince1970: 1_000)

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], builds: [AgentBuildResult] = [],
                        builder: (any AgentBuilding)? = nil, caps: AgentRunner.Caps = .init(),
                        wrap: (ScriptedBackend) -> any AgentBackend = { $0 },
                        onDelta: @escaping @Sendable (AgentDelta) -> Void = { _ in })
    throws -> (AgentRunner, ScriptedBackend, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunnerTests-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder ?? FakeBuilder(builds), isKnownSymbol: { _ in true })
    let runner = AgentRunner(backend: wrap(backend), executor: executor, model: .opus, caps: caps,
                             clock: { fixedNow }, onDelta: onDelta)
    return (runner, backend, store, project)
}

private func resultBlocks(_ message: AgentMessage?) -> [ContentBlock] { message?.content ?? [] }

/// Folds a run's deltas into an `AgentStreamText` the way the chat session does.
private final class StreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stream = AgentStreamText()
    func apply(_ delta: AgentDelta) { lock.withLock { stream = stream.applying(delta, turn: 1) } }
    var value: AgentStreamText { lock.withLock { stream } }
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerTests {
    @Test func seedsOneUserMessageWithThePromptAndFileList() async throws {
        let (runner, backend, _, _) = try makeRunner([done])
        await runner.run(prompt: "a counter")
        let first = try #require(backend.requests.first)
        #expect(first.system == AgentPrompt.system)
        #expect(first.tools == AgentTools.specs)
        #expect(first.messages.count == 1 && first.messages[0].role == .user)
        guard case .text(let text) = first.messages[0].content[0] else { Issue.record("not text"); return }
        #expect(text.contains("a counter") && text.contains("App.swift") && text.contains("ContentView.swift"))
    }

    @Test func happyPathWritesBuildsAndSucceeds() async throws {
        let (runner, _, store, project) = try makeRunner(
            [tools(write("w1")), tools(build("b1")), done], builds: [.succeeded])
        let before = try store.read(file: "ContentView.swift", in: project.id)
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.succeeded(launched: true)))
        #expect(runner.turns == 3)
        #expect(runner.builds == 1)
        #expect(runner.failedBuilds == 0)
        #expect(try store.read(file: "ContentView.swift", in: project.id) == "struct X {}")
        let written = runner.log.first { if case .fileWritten = $0.kind { true } else { false } }
        let expected = LineDiff.compute(old: before, new: "struct X {}")
        #expect(written?.kind == .fileWritten(name: "ContentView.swift", bytes: 11, linesAdded: expected.added,
                                              linesRemoved: expected.removed))
        #expect(written.flatMap { runner.hunks[$0.id] } == expected.hunk)
        #expect(runner.log.contains { $0.kind == .build(succeeded: true, errorCount: 0, errors: nil) })
    }

    @Test func aFailedBuildLogsAtMostThreeErrorsAndNoWarnings() async throws {
        let diagnostics = (1...5).map { Diagnostic(file: "ContentView.swift", line: $0, column: 1, severity: .error, message: "e\($0)") }
            + [Diagnostic(file: "ContentView.swift", line: 9, column: 1, severity: .warning, message: "w")]
        let (runner, _, _, _) = try makeRunner([tools(build("b1")), done], builds: [.failed(diagnostics), .succeeded])
        await runner.run(prompt: "p")
        let failed = runner.log.compactMap { entry -> [AgentBuildError]? in
            if case .build(false, _, let errors) = entry.kind { errors } else { nil }
        }
        #expect(failed.first?.map(\.message) == ["e1", "e2", "e3"])
        #expect(runner.log.contains { $0.kind == .build(succeeded: false, errorCount: 5, errors: failed.first) })
    }

    @Test func aStreamedWriteThatFailsValidationLeavesNoLiveCardOnceTheLogLands() async throws {
        let seen = StreamBox()
        let steps: [ScriptedBackend.Step] = [tools(write("w1", "../escape.swift")), done]
        let (runner, _, _, _) = try makeRunner(steps, wrap: { _ in ScriptedBackend(steps, streamsToolInput: true) },
                                              onDelta: { delta in seen.apply(delta) })
        await runner.run(prompt: "p")
        let streamed = seen.value
        #expect(streamed.liveWrite != nil, "the previews did stream, so the card would have stuck")
        #expect(runner.log.contains { if case .toolError = $0.kind { true } else { false } })
        #expect(streamed.settling(afterLog: runner.log[...], phase: runner.phase).liveWrite == nil)
    }

    @Test func fileToolCallsAreLoggedWithTheirFileName() async throws {
        let (runner, _, _, _) = try makeRunner(
            [tools(write("w1", "Model.swift"), call("r1", "read_file", #"{"name":"App.swift"}"#), build("b1")), done],
            builds: [.succeeded])
        await runner.run(prompt: "p")
        let calls = runner.log.compactMap { entry -> AgentLogEntry.Kind? in
            if case .toolCall = entry.kind { entry.kind } else { nil }
        }
        #expect(calls == [.toolCall(name: "write_file", target: "Model.swift"),
                          .toolCall(name: "read_file", target: "App.swift"),
                          .toolCall(name: "build", target: nil)])
    }

    @Test func threeFailedBuildsThenSuccessSucceeds() async throws {
        let fail = AgentBuildResult.failed([compileError])
        let (runner, _, _, _) = try makeRunner(
            [tools(build("1")), tools(build("2")), tools(build("3")), tools(build("4")), done],
            builds: [fail, fail, fail, .succeeded])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.succeeded(launched: true)))
        #expect(runner.failedBuilds == 3)
        #expect(runner.builds == 4)
    }

    @Test func theFourthFailedBuildStopsTheRunWithNoFurtherModelCall() async throws {
        let fail = AgentBuildResult.failed([compileError])
        let (runner, backend, _, _) = try makeRunner(
            [tools(build("1")), tools(build("2")), tools(build("3")), tools(build("4")), done, done], builds: [fail, fail, fail, fail])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.failedBuilds([compileError])))
        #expect(runner.failedBuilds == 4)
        #expect(backend.requests.count == 4)
    }

    @Test func turnFortyOneIsNeverRequested() async throws {
        let (runner, backend, _, _) = try makeRunner(Array(repeating: tools(call("t", "list_files", "{}")), count: 45))
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.turnLimit))
        #expect(backend.requests.count == 40)
        #expect(runner.turns == 40)
    }

    @Test func hittingTheTurnCapRightAfterASuccessfulBuildStillSucceeds() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(build("b")), done], builds: [.succeeded], caps: .init(maxTurns: 1))
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.succeeded(launched: true)))
        #expect(backend.requests.count == 1)
    }

    @Test func hittingTheTurnCapWithUnbuiltEditsIsStillTheTurnLimit() async throws {
        let (runner, _, _, _) = try makeRunner([tools(build("b")), tools(write("w")), done], builds: [.succeeded],
                                               caps: .init(maxTurns: 2))
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.turnLimit))
    }

    @Test func twoParallelToolUsesGetOneUserMessageWithResultsInBlockOrder() async throws {
        let (runner, backend, _, _) = try makeRunner(
            [tools(call("a", "list_files", "{}"), write("b"), call("c", "read_file", #"{"name":"App.swift"}"#)), done])
        await runner.run(prompt: "p")
        let reply = backend.requests[1].messages.last
        #expect(reply?.role == .user)
        let results = resultBlocks(reply)
        #expect(results.count == 3)
        let ids = results.compactMap { block -> String? in if case .toolResult(let id, _, _, _, _) = block { id } else { nil } }
        #expect(ids == ["a", "b", "c"])
    }

    @Test func invalidToolInputIsAnErrorResultAndTheLoopContinues() async throws {
        let (runner, backend, _, _) = try makeRunner(
            [tools(call("a", "write_file", #"{"name":"../x.swift","contents":""}"#)), done])
        await runner.run(prompt: "p")
        guard case .toolResult(let id, let text, let isError, _, _)? = resultBlocks(backend.requests[1].messages.last).first else {
            Issue.record("no result"); return
        }
        #expect(id == "a" && isError && text.contains("not a valid file name"))
        #expect(backend.requests.count >= 2)
    }

    @Test func truncatedToolInputWithMaxTokensIsAnErrorResultAndTheLoopContinues() async throws {
        let truncated = ContentBlock.toolUse(id: "a", name: "write_file", input: nil, rawInput: #"{"name":"Big.swift","cont"#)
        let (runner, backend, store, project) = try makeRunner([turn(.maxTokens, [truncated]), done])
        await runner.run(prompt: "p")
        guard case .toolResult(_, let text, let isError, _, _)? = resultBlocks(backend.requests[1].messages.last).first else {
            Issue.record("no result"); return
        }
        #expect(isError && text == AgentRunner.cutOffCall)
        #expect(try store.load(project.id).fileOrder == ["App.swift", "ContentView.swift"])
    }

    @Test func aCutOffTurnRunsItsCompleteCallsAndRejectsTheLastOne() async throws {
        // The last call's input parses, but the turn hit max_tokens, so it may be cut short: it must not run.
        let (runner, backend, store, project) = try makeRunner(
            [turn(.maxTokens, [write("a", "First.swift"), write("b", "Second.swift")]), done])
        await runner.run(prompt: "p")
        let files = try store.load(project.id).fileOrder
        #expect(files.contains("First.swift"))
        #expect(!files.contains("Second.swift"))
        let results = resultBlocks(backend.requests[1].messages.last).compactMap { block -> (String, String, Bool)? in
            if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
        }
        #expect(results.map(\.0) == ["a", "b"])
        #expect(results[0].2 == false)
        #expect(results[1].1 == "Your output was cut off before this call finished. Make smaller edits (edit_file) and try again.")
        #expect(results[1].2)
        #expect(runner.log.contains { if case .toolError(let name, _) = $0.kind { name == "write_file" } else { false } })
    }

    @Test func aCutOffTurnThatEndsInTextRunsEveryCall() async throws {
        // Output ran out in text after the call, so the call's input is complete.
        let (runner, _, store, project) = try makeRunner([turn(.maxTokens, [write("a", "First.swift"), .text("Next I")]), done])
        await runner.run(prompt: "p")
        #expect(try store.load(project.id).fileOrder.contains("First.swift"))
    }

    @Test func maxTokensWithoutAToolCallStopsAsCutOff() async throws {
        let (runner, backend, _, _) = try makeRunner([turn(.maxTokens, [.text("partial")]), done])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.apiError("output cut off")))
        #expect(backend.requests.count == 1)
    }

    @Test func pauseTurnIsAnErrorAndNeverSendsAPrefillRequest() async throws {
        let (runner, backend, _, _) = try makeRunner([turn(.pauseTurn, [.text("working")]), done])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.apiError("unexpected pause_turn")))
        #expect(backend.requests.count == 1)
    }

    @Test func refusalStopsWithItsCategory() async throws {
        let (runner, backend, _, _) = try makeRunner([turn(.refusal(category: "cyber"), []), done])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.refused(category: "cyber")))
        #expect(backend.requests.count == 1)
    }

    @Test func unauthorizedMapsToNeedsKey() async throws {
        let (runner, _, _, _) = try makeRunner([.failure(AgentError.unauthorized)])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.needsKey))
    }

    @Test func httpErrorsMapToApiErrorWithTheBodyVerbatim() async throws {
        let body = #"{"error":{"message":"max_tokens too big"}}"#
        let (runner, _, _, _) = try makeRunner([.failure(AgentError.http(status: 400, body: body))])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.apiError(body)))
    }

    @Test func otherTransportErrorsMapToApiError() async throws {
        let (runner, _, _, _) = try makeRunner([.failure(AgentError.overloaded)])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.apiError(AgentError.overloaded.localizedDescription)))
    }

    @Test func cancellingMidTurnEndsCancelled() async throws {
        let (runner, backend, _, _) = try makeRunner([.hang, done])
        let task = Task { await runner.run(prompt: "p") }
        while backend.requests.isEmpty { await Task.yield() }
        task.cancel()
        await task.value
        #expect(runner.phase == .finished(.cancelled))
    }

    @Test func cancelReachesARunDrivenThroughRun() async throws {
        let (runner, backend, _, _) = try makeRunner([.hang, done])
        let driver = Task { await runner.run(prompt: "p") }
        while backend.requests.isEmpty { await Task.yield() }
        runner.cancel()
        var spins = 0
        while !runner.isFinished && spins < 10_000 { await Task.yield(); spins += 1 }
        driver.cancel() // safety net so a regression fails instead of hanging
        await driver.value
        #expect(runner.phase == .finished(.cancelled))
        #expect(spins < 10_000, "cancel() never reached the run")
    }

    @Test func activeSecondsCountFromTheStartAndLeaveOutNothingWhileTheModelThinks() async throws {
        let (runner, backend, _, _) = try makeRunner([.hang])
        #expect(runner.activeSeconds(at: fixedNow.addingTimeInterval(90)) == 0, "not started yet")
        runner.start(prompt: "p")
        while backend.requests.isEmpty { await Task.yield() }
        #expect(runner.activeSeconds(at: fixedNow.addingTimeInterval(90)) == 90)
        runner.cancel()
        while !runner.isFinished { await Task.yield() }
    }

    @Test func startAndCancelDriveTheSameStateMachine() async throws {
        let (runner, backend, _, _) = try makeRunner([.hang])
        runner.start(prompt: "p")
        while backend.requests.isEmpty { await Task.yield() }
        runner.cancel()
        while !runner.isFinished { await Task.yield() }
        #expect(runner.phase == .finished(.cancelled))
    }

    @Test func cancellingDuringABuildAwaitsTheBuildThenStops() async throws {
        let gate = GatedBuilder()
        let (runner, backend, _, _) = try makeRunner([tools(build("b")), done], builder: gate)
        let task = Task { await runner.run(prompt: "p") }
        while !gate.isWaiting { await Task.yield() }
        task.cancel()
        for _ in 0..<20 { await Task.yield() }
        #expect(!gate.didFinish)
        #expect(runner.phase == .building)
        gate.release(.succeeded)
        await task.value
        #expect(gate.didFinish)
        #expect(!gate.sawCancellation, "the build must run to completion, not see the run's cancellation")
        #expect(runner.phase == .finished(.cancelled))
        #expect(backend.requests.count == 1)
    }

    @Test func cancellingWhileARetryBackoffSleepsEndsCancelled() async throws {
        let (runner, backend, _, _) = try makeRunner([.failure(AgentError.overloaded), done], wrap: {
            RetryingBackend(inner: $0, sleep: { _ in try await Task.sleep(nanoseconds: UInt64.max) }, random: { 0 })
        })
        let task = Task { await runner.run(prompt: "p") }
        while backend.requests.isEmpty { await Task.yield() }
        for _ in 0..<50 { await Task.yield() } // let it reach the sleep
        task.cancel()
        await task.value
        #expect(runner.phase == .finished(.cancelled))
        #expect(backend.requests.count == 1)
    }

    @Test func deltasAreDeliveredInOrderOnTheMainActor() async throws {
        let seen = Box<[(AgentDelta, Bool)]>([])
        let (runner, _, _, _) = try makeRunner(
            [tools(write("w1")), turn(.endTurn, [.text("a"), .text("b")]), turn(.endTurn, [.text("c")])],
            onDelta: { d in seen.mutate { $0.append((d, Thread.isMainThread)) } })
        await runner.run(prompt: "p")
        #expect(seen.value.map(\.0) == [.text("a"), .text("b"), .text("c")])
        #expect(seen.value.allSatisfy { $0.1 }, "onDelta ran off the main thread")
    }

    @Test func anEditAfterASuccessfulBuildTriggersOneNudge() async throws {
        let (runner, backend, _, _) = try makeRunner(
            [tools(write("w1")), tools(build("b1")), tools(write("w2", "ContentView.swift", "struct Y {}")), done,
             tools(build("b2")), done], builds: [.succeeded, .succeeded])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.succeeded(launched: true)))
        let afterNudge = backend.requests[4].messages
        guard case .text(let nudge)? = afterNudge.last?.content.first else { Issue.record("no nudge"); return }
        #expect(afterNudge.last?.role == .user)
        #expect(nudge.contains("build()"))
        #expect(runner.builds == 2)
    }

    @Test func endingTurnWithoutEverBuildingIsNudgedThenStopsOnTheSecondBareEndTurn() async throws {
        // A write makes this a build request: a bare end of turn is nudged, then ends without a build.
        let (runner, backend, _, _) = try makeRunner([tools(write("w1")), done, done, done])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.endedWithoutBuild))
        #expect(backend.requests.count == 3)
    }

    @Test func theNudgeCountsTowardTheTurnCap() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(write("w1")), done, done], caps: .init(maxTurns: 2, maxFailedBuilds: 4))
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.turnLimit))
        #expect(backend.requests.count == 2)
    }

    @Test func anUnavailableBuildStopsTheRun() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(build("b")), done], builds: [.unavailable("a build is already running")])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.buildUnavailable("a build is already running")))
        #expect(runner.builds == 0)
        #expect(backend.requests.count == 1)
    }

    @Test func opaqueBlocksReachTheNextRequestUnchanged() async throws {
        let thinking = try JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"sig=="}"#)
        let content: [ContentBlock] = [.opaque(thinking), .text("go"), call("a", "list_files", "{}")]
        let (runner, backend, _, _) = try makeRunner([turn(.toolUse, content), done])
        await runner.run(prompt: "p")
        let assistant = backend.requests[1].messages[1]
        #expect(assistant.role == .assistant)
        #expect(assistant.content == content)
    }

    @Test func usageAndCostAccumulateAcrossTurnsUsingTheServedModel() async throws {
        let u1 = TokenUsage(input: 1_000_000, output: 0)
        let u2 = TokenUsage(input: 1_000_000, output: 0)
        let (runner, _, _, _) = try makeRunner([
            turn(.toolUse, [call("a", "list_files", "{}")], usage: u1, model: "claude-opus-5-5"),
            turn(.endTurn, [.text("x")], usage: u2, model: "claude-sonnet-5-5"),
            turn(.endTurn, [.text("x")], usage: TokenUsage(), model: "claude-sonnet-5-5"),
        ])
        await runner.run(prompt: "p")
        #expect(runner.usage == u1 + u2)
        #expect(abs((runner.costUSD ?? 0) - 6) < 1e-9)
        #expect(runner.servedModels == ["claude-opus-5-5", "claude-sonnet-5-5"])
        #expect(runner.log.filter { if case .turnUsage = $0.kind { true } else { false } }.count == runner.turns)
    }

    @Test func anUnpricedModelMakesTheTotalCostUnknown() async throws {
        let (runner, _, _, _) = try makeRunner([turn(.endTurn, [.text("x")], usage: TokenUsage(input: 5), model: "mystery-1"), done])
        await runner.run(prompt: "p")
        #expect(runner.costUSD == nil)
    }

    @Test func aSecondRunOnTheSameRunnerIsIgnored() async throws {
        let (runner, backend, _, _) = try makeRunner([done, done, done, done])
        await runner.run(prompt: "p")
        let before = backend.requests.count
        await runner.run(prompt: "again")
        #expect(backend.requests.count == before)
    }

    @Test func makeRecordSummarisesTheRun() async throws {
        let (runner, _, _, _) = try makeRunner([tools(write("w")), tools(build("b")), done], builds: [.succeeded])
        await runner.run(prompt: "a counter")
        let record = runner.makeRecord()
        #expect(record.prompt == "a counter")
        #expect(record.outcome == "succeeded")
        #expect(record.turns == 3 && record.builds == 1 && record.failedBuilds == 0)
        #expect(record.wallTimeSeconds == 0)
        #expect(record.files.map(\.name) == ["App.swift", "ContentView.swift"])
        #expect(record.files.last?.contents == "struct X {}")
    }

    @Test func aKeyEchoedByTheServerNeverReachesTheLogOrTheRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunnerKey-\(UUID().uuidString)")
        let store = ProjectStore(root: root)
        let project = try store.create(name: "T")
        let transport = FakeTransport([FakeTransport.status(400, body: "bad x-api-key \(sentinelKey)")])
        let backend = ClaudeBackend(apiKey: sentinelKey, model: .opus, transport: transport)
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: FakeBuilder([]), isKnownSymbol: { _ in true })
        let runner = AgentRunner(backend: backend, executor: executor, model: .opus, clock: { fixedNow })
        await runner.run(prompt: "p")
        guard case .finished(.apiError(let message)) = runner.phase else { Issue.record("expected apiError"); return }
        let record = String(decoding: try runner.makeRecord().encoded(), as: UTF8.self)
        #expect(!record.contains(sentinelKey))
        #expect(!String(describing: runner.log).contains(sentinelKey))
        #expect(!message.contains(sentinelKey))
    }
}
