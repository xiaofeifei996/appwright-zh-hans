import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private struct SucceedingBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(by seconds: Double) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Plays the user: records each batch, suspends until `answer` or cancellation, and signals arrival on `batches`.
@MainActor
private final class AskProbe {
    let batches: AsyncStream<AgentQuestionBatch>
    private let arrival: AsyncStream<AgentQuestionBatch>.Continuation
    private var waiting: CheckedContinuation<[AgentAnswer], any Error>?
    private(set) var callCount = 0

    init() { (batches, arrival) = AsyncStream.makeStream() }

    var handler: AgentQuestionHandler {
        { [self] batch in try await ask(batch) }
    }

    private func ask(_ batch: AgentQuestionBatch) async throws -> [AgentAnswer] {
        callCount += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                arrival.yield(batch)
            }
        } onCancel: {
            Task { @MainActor in self.waiting?.resume(throwing: CancellationError()); self.waiting = nil }
        }
    }

    func nextBatch() async -> AgentQuestionBatch? {
        for await batch in batches { return batch }
        return nil
    }

    func answer(_ answers: [AgentAnswer]) {
        waiting?.resume(returning: answers)
        waiting = nil
    }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func ask(_ id: String, count: Int = 2) -> ContentBlock {
    let items = (1...count).map { #"{"id":"q\#($0)","question":"Q\#($0)?","options":["A","B"],"allow_text":true}"# }
    return call(id, "ask_user", #"{"questions":[\#(items.joined(separator: ","))]}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

private let youDecide: AgentQuestionHandler = { batch in
    batch.questions.map { AgentAnswer(questionID: $0.id, youDecide: true) }
}

private final class Checkpoints: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[AgentMessage]] = []
    func add(_ messages: [AgentMessage]) { lock.withLock { all.append(messages) } }
    var snapshots: [[AgentMessage]] { lock.withLock { all } }
}

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], askUser: AgentQuestionHandler?, clock: FakeClock = FakeClock(),
                        checkpoints: Checkpoints = Checkpoints(), caps: AgentRunner.Caps = .init())
    throws -> (AgentRunner, ScriptedBackend, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunnerQuestions-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let runner = AgentRunner(
        backend: backend, executor: ProjectToolExecutor(store: store, projectID: project.id, builder: SucceedingBuilder(), isKnownSymbol: { _ in true }),
        model: .opus, caps: caps, clock: { clock.now }, askUser: askUser,
        onCheckpoint: { checkpoints.add($0) })
    return (runner, backend, store, project)
}

private func toolResults(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerQuestionsTests {
    @Test func askUserSuspendsTheRunWithAnAssistantToolUseCheckpointed() async throws {
        let probe = AskProbe()
        let checkpoints = Checkpoints()
        let (runner, backend, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done],
                                                     askUser: probe.handler, checkpoints: checkpoints)
        let run = Task { await runner.run(prompt: "p") }
        let batch = try #require(await probe.nextBatch())

        #expect(batch.toolUseID == "a1")
        #expect(batch.questions.map(\.id) == ["q1", "q2"])
        #expect(runner.phase == .asking(batch))
        #expect(backend.requests.count == 1)
        let last = try #require(checkpoints.snapshots.last?.last)
        #expect(last.role == .assistant)
        #expect(last.content.contains { if case .toolUse(let id, "ask_user", _, _) = $0 { id == "a1" } else { false } })

        probe.answer(batch.questions.map { AgentAnswer(questionID: $0.id, choice: "A") })
        await run.value
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func theAnswersArriveAsTheMatchingToolResult() async throws {
        let probe = AskProbe()
        let (runner, backend, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done], askUser: probe.handler)
        let run = Task { await runner.run(prompt: "p") }
        let batch = try #require(await probe.nextBatch())
        probe.answer([AgentAnswer(questionID: "q1", choice: "B"), AgentAnswer(questionID: "q2", youDecide: true)])
        await run.value

        let second = try #require(backend.requests.dropFirst().first)
        let result = try #require(toolResults(second.messages.last).first)
        #expect(result.id == "a1" && !result.isError)
        #expect(result.text == AskUser.result(for: batch.questions, answers: [
            AgentAnswer(questionID: "q1", choice: "B"), AgentAnswer(questionID: "q2", youDecide: true)]))
        #expect(runner.log.contains { $0.kind == .askedQuestions(count: 2) })
        #expect(runner.questionRounds == [QuestionRound(asked: 2, answered: 1)])
        #expect(runner.askRounds == 1)
    }

    @Test func theRecordCountsQuestionRoundsAndOmitsThemWhenNothingWasAsked() async throws {
        let (asking, _, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done], askUser: youDecide)
        await asking.run(prompt: "p")
        #expect(asking.makeRecord().questions == [QuestionRound(asked: 2, answered: 0)])

        let (quiet, _, _, _) = try makeRunner([tools(build("b1")), done], askUser: youDecide)
        await quiet.run(prompt: "p")
        #expect(quiet.makeRecord().questions == nil)
    }

    @Test func theFourthAskRoundGetsTheDecideYourselfErrorWithoutCallingTheHandler() async throws {
        var calls = 0
        let counting: AgentQuestionHandler = { batch in calls += 1; return try await youDecide(batch) }
        let (runner, backend, _, _) = try makeRunner(
            [tools(ask("a1")), tools(ask("a2")), tools(ask("a3")), tools(ask("a4")), tools(build("b1")), done],
            askUser: counting)
        await runner.run(prompt: "p")

        #expect(calls == 3)
        let fifth = try #require(backend.requests.dropFirst(4).first)
        let result = try #require(toolResults(fifth.messages.last).first)
        #expect(result.isError && result.text.contains("Decide the rest yourself"))
        #expect(runner.askRounds == 3)
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func anAskMixedWithOtherToolsRunsThemAndErrorsTheAsk() async throws {
        var calls = 0
        let counting: AgentQuestionHandler = { batch in calls += 1; return try await youDecide(batch) }
        let (runner, backend, store, project) = try makeRunner(
            [tools(write("w1"), ask("a1")), tools(build("b1")), done], askUser: counting)
        await runner.run(prompt: "p")

        #expect(calls == 0)
        #expect(try store.read(file: "ContentView.swift", in: project.id) == "struct X {}")
        let second = try #require(backend.requests.dropFirst().first)
        let results = toolResults(second.messages.last)
        #expect(results.map(\.id) == ["w1", "a1"])
        #expect(results[1].isError && results[1].text.contains("only tool call"))
        #expect(runner.askRounds == 0)
    }

    @Test func cancellingWhileAskingLeavesAValidThreadClosedWithNotRun() async throws {
        let probe = AskProbe()
        let (runner, _, _, _) = try makeRunner([tools(ask("a1")), done], askUser: probe.handler)
        let run = Task { await runner.run(prompt: "p") }
        _ = await probe.nextBatch()
        runner.cancel()
        await run.value

        #expect(runner.phase == .finished(.cancelled))
        let result = try #require(toolResults(runner.messages.last).first)
        #expect(result.id == "a1" && result.isError && result.text == AgentRunner.notRun)
        let thread = AgentThread(model: "claude-opus-5-5", messages: runner.messages)
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)).messages == runner.messages)
    }

    @Test func withoutAHandlerTheAskIsAnErrorResultSoTheRunNeverHangs() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done], askUser: nil)
        await runner.run(prompt: "p")

        let second = try #require(backend.requests.dropFirst().first)
        let result = try #require(toolResults(second.messages.last).first)
        #expect(result.isError && result.text.contains("The user isn't available"))
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func invalidAnswersEndTheRunAndLeaveAValidThread() async throws {
        let bad: AgentQuestionHandler = { _ in [AgentAnswer(questionID: "q1", choice: "Purple")] }
        let (runner, _, _, _) = try makeRunner([tools(ask("a1")), done], askUser: bad)
        await runner.run(prompt: "p")

        guard case .finished(.apiError(let message)) = runner.phase else { Issue.record("phase \(runner.phase)"); return }
        #expect(message.contains("invalid answers"))
        #expect(toolResults(runner.messages.last).first?.text == AgentRunner.notRun)
    }

    @Test func aHandlerThatThrowsEndsTheRunWithoutHanging() async throws {
        struct Boom: Error {}
        let (runner, _, _, _) = try makeRunner([tools(ask("a1")), done], askUser: { _ in throw Boom() })
        await runner.run(prompt: "p")
        guard case .finished(.apiError) = runner.phase else { Issue.record("phase \(runner.phase)"); return }
    }

    @Test func waitingForTheUserAddsNoTurnsAndNoWallTime() async throws {
        let clock = FakeClock()
        let waiting: AgentQuestionHandler = { batch in
            clock.advance(by: 600)
            return try await youDecide(batch)
        }
        let (runner, backend, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done],
                                                     askUser: waiting, clock: clock)
        await runner.run(prompt: "p")

        #expect(runner.turns == 3 && backend.requests.count == 3)
        #expect(runner.wallTimeSeconds == 0)
    }

    @Test func wallTimeIsLiveAndExcludesTheAskInProgress() async throws {
        let clock = FakeClock()
        let probe = AskProbe()
        let (runner, _, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done],
                                               askUser: probe.handler, clock: clock)
        let run = Task { await runner.run(prompt: "p") }
        let batch = try #require(await probe.nextBatch())
        clock.advance(by: 300)
        #expect(runner.wallTimeSeconds == 0)
        probe.answer(batch.questions.map { AgentAnswer(questionID: $0.id, youDecide: true) })
        await run.value
        #expect(runner.wallTimeSeconds == 0)
    }
}

private func listFiles(_ id: String) -> ContentBlock { call(id, "list_files", "{}") }

/// A thread that ends with the user's message answering `a1`, as a resumed request would.
private let resumedThread: [AgentMessage] = [
    AgentMessage(role: .user, content: [.text("Build this iOS app")]),
    AgentMessage(role: .assistant, content: [ask("a1", count: 1)]),
    AgentMessage(role: .user, content: [.toolResult(toolUseID: "a1", text: "{}", isError: false)]),
]

@MainActor @Suite struct AgentRunnerResumeTests {
    @Test func aResumedRunHasOnlyTheTurnsLeftInItsBudget() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(listFiles("t")), tools(listFiles("u"))], askUser: nil)
        await runner.run(resuming: resumedThread, progress: .init(turns: 39), prompt: "p")

        #expect(backend.requests.count == 1)
        #expect(runner.turns == 40)
        #expect(runner.phase == .finished(.turnLimit))
    }

    @Test func aResumedRunThatAlreadyBuiltAndIsCleanSucceedsWhenItEndsItsTurn() async throws {
        let (runner, _, _, _) = try makeRunner([done], askUser: nil)
        await runner.run(resuming: resumedThread, progress: .init(turns: 3, builds: 1, lastBuildSucceeded: true), prompt: "p")
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func aResumedRunThatWroteSinceItsBuildIsNudgedToBuildAgain() async throws {
        let (runner, backend, _, _) = try makeRunner([done, tools(build("b1")), done], askUser: nil)
        await runner.run(resuming: resumedThread, progress: .init(turns: 3, lastBuildSucceeded: true, dirty: true), prompt: "p")
        #expect(backend.requests.count == 3)
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func countersAndTheAskCapCarryOverIntoTheRecord() async throws {
        let progress = AgentRunner.Progress(
            turns: 4, builds: 2, failedBuilds: 1, askRounds: 3, questionRounds: [QuestionRound(asked: 2, answered: 1)],
            usage: TokenUsage(input: 10, output: 5), knownCostUSD: 0.5, servedModels: ["claude-opus-5-5"],
            log: [AgentLogEntry(id: 0, kind: .askedQuestions(count: 2))], lastBuildSucceeded: true, wallTimeSeconds: 42)
        let (runner, backend, _, _) = try makeRunner([tools(ask("a2")), done], askUser: youDecide)
        await runner.run(resuming: resumedThread, progress: progress, prompt: "p")

        // Three rounds were already used, so the new ask is refused without reaching the handler.
        let second = try #require(backend.requests.dropFirst().first)
        #expect(toolResults(second.messages.last).first?.isError == true)
        let record = runner.makeRecord()
        #expect(record.turns == 6 && record.builds == 2 && record.failedBuilds == 1)
        #expect(record.usage.input == 10 && record.estimatedCostUSD == 0.5)
        #expect(record.wallTimeSeconds == 42)
        #expect(runner.log.first?.kind == .askedQuestions(count: 2))
        #expect(runner.log.map(\.id) == Array(0..<runner.log.count))
    }

    @Test func progressTracksTheRunAndRoundTripsThroughJSON() async throws {
        let (runner, _, _, _) = try makeRunner([tools(ask("a1")), tools(build("b1")), done], askUser: youDecide)
        await runner.run(prompt: "p")
        let progress = runner.progress

        #expect(progress.turns == 3 && progress.builds == 1 && progress.askRounds == 1)
        #expect(progress.lastBuildSucceeded && !progress.dirty)
        #expect(progress.questionRounds == [QuestionRound(asked: 2, answered: 0)])
        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: JSONEncoder().encode(progress))
        #expect(decoded == progress)
    }

    @Test func progressCheckpointedWhileAskingHoldsTheStateAtTheAsk() async throws {
        let probe = AskProbe()
        var atAsk: AgentRunner.Progress?
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunnerQuestions-\(UUID().uuidString)")
        let store = ProjectStore(root: root)
        let project = try store.create(name: "T")
        var runnerRef: AgentRunner?
        let runner = AgentRunner(
            backend: ScriptedBackend([tools(write("w1")), tools(ask("a1")), done]),
            executor: ProjectToolExecutor(store: store, projectID: project.id, builder: SucceedingBuilder(), isKnownSymbol: { _ in true }),
            model: .opus, askUser: probe.handler,
            onCheckpoint: { _ in if case .asking? = runnerRef?.phase { atAsk = runnerRef?.progress } })
        runnerRef = runner
        let run = Task { await runner.run(prompt: "p") }
        let batch = try #require(await probe.nextBatch())
        probe.answer(batch.questions.map { AgentAnswer(questionID: $0.id, youDecide: true) })
        await run.value

        let snapshot = try #require(atAsk)
        #expect(snapshot.turns == 2 && snapshot.dirty)
        #expect(snapshot.askRounds == 1 && snapshot.questionRounds.isEmpty)
        #expect(snapshot.log.last?.kind == .askedQuestions(count: 2))
    }
}
