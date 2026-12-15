import Testing
import Foundation
@testable import EditRunKit

// MARK: Helpers

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [AgentBuildResult]
    init(_ results: [AgentBuildResult]) { self.results = results }
    func build(projectID: UUID) async -> AgentBuildResult {
        lock.withLock { results.isEmpty ? .succeeded : results.removeFirst() }
    }
}

private final class GatedBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgentBuildResult, Never>?
    var isWaiting: Bool { lock.withLock { continuation != nil } }
    func build(projectID: UUID) async -> AgentBuildResult {
        await withCheckedContinuation { c in lock.withLock { continuation = c } }
    }
    func release(_ result: AgentBuildResult) {
        let c = lock.withLock { () -> CheckedContinuation<AgentBuildResult, Never>? in
            defer { continuation = nil }
            return continuation
        }
        c?.resume(returning: result)
    }
}

private final class Checkpoints: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[AgentMessage]] = []
    func add(_ messages: [AgentMessage]) { lock.withLock { all.append(messages) } }
    var snapshots: [[AgentMessage]] { lock.withLock { all } }
}

private let compileError = Diagnostic(file: "ContentView.swift", line: 4, column: 9, severity: .error, message: "boom")
private let notRun = "Not run: the request stopped."

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func turn(_ stop: StopReason, _ content: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step { turn(.toolUse, blocks) }
private let done: ScriptedBackend.Step = turn(.endTurn, [.text("Done.")])

private func user(_ text: String) -> AgentMessage { AgentMessage(role: .user, content: [.text(text)]) }
private func assistant(_ text: String) -> AgentMessage { AgentMessage(role: .assistant, content: [.text(text)]) }

/// Roles alternate from a user message, and every assistant tool_use is answered by the next message.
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

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], builds: [AgentBuildResult] = [],
                        builder: (any AgentBuilding)? = nil, checkpoints: Checkpoints = Checkpoints())
    throws -> (AgentRunner, ScriptedBackend, Checkpoints) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("SeededRunner-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder ?? FakeBuilder(builds), isKnownSymbol: { _ in true })
    let runner = AgentRunner(backend: backend, executor: executor, model: .opus,
                             onCheckpoint: { checkpoints.add($0) })
    return (runner, backend, checkpoints)
}

// MARK: Tests

@MainActor @Suite struct AgentRunnerSeededTests {
    @Test func aSeededRunSendsThePriorThreadAndTheNewMessageUnchanged() async throws {
        let thinking = try JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"s=="}"#)
        let thread = [user("one"),
                      AgentMessage(role: .assistant, content: [.opaque(thinking), .text("ok")]),
                      user("two")]
        let (runner, backend, _) = try makeRunner([tools(build("b")), done])
        await runner.run(messages: thread, prompt: "two")
        let first = try #require(backend.requests.first)
        #expect(first.messages == thread)
        #expect(first.system == AgentPrompt.system)
        #expect(Array(runner.messages.prefix(thread.count)) == thread)
        #expect(runner.messages.count == thread.count + 3)
        #expect(runner.messages.last == AgentMessage(role: .assistant, content: [.text("Done.")]))
        #expect(runner.makeRecord().prompt == "two")
    }

    @Test(arguments: [[AgentMessage](), [AgentMessage(role: .user, content: [.text("a")]), AgentMessage(role: .assistant, content: [.text("b")])]])
    func aThreadNotEndingInAUserMessageIsRejectedWithoutACall(_ thread: [AgentMessage]) async throws {
        let (runner, backend, checkpoints) = try makeRunner([done])
        await runner.run(messages: thread, prompt: "p")
        #expect(runner.phase == .finished(.apiError("invalid thread")))
        #expect(backend.requests.isEmpty)
        #expect(checkpoints.snapshots.isEmpty)
    }

    @Test func makeRecordCarriesTheThreadRequestIndex() async throws {
        let (runner, _, _) = try makeRunner([done])
        await runner.run(messages: [user("p")], prompt: "p")
        #expect(runner.makeRecord(threadRequest: 3).threadRequest == 3)
        #expect(runner.makeRecord().threadRequest == nil)
    }

    @Test func startWithMessagesRunsOnTheSameStateMachine() async throws {
        let (runner, backend, _) = try makeRunner([done])
        runner.start(messages: [user("hi")], prompt: "hi")
        while !runner.isFinished { await Task.yield() }
        #expect(backend.requests.first?.messages == [user("hi")])
    }

    @Test func theFourthFailedBuildClosesTheThreadAnsweringEveryToolUse() async throws {
        let fail = AgentBuildResult.failed([compileError])
        let (runner, backend, _) = try makeRunner(
            [tools(build("1")), tools(build("2")), tools(build("3")), tools(build("4"), write("w9")), done],
            builds: [fail, fail, fail, fail])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.failedBuilds([compileError])))
        #expect(backend.requests.count == 4)
        let last = try #require(runner.messages.last)
        #expect(last.role == .user)
        let answers = results(last)
        #expect(answers.map(\.id) == ["4", "w9"])
        #expect(answers[0].isError && answers[0].text.hasPrefix("Build failed"))
        #expect(answers[1].isError && answers[1].text == notRun)
        #expect(isValidThread(runner.messages))
    }

    @Test func cancellingBetweenToolCallsLeavesTheLaterCallAnsweredAsNotRun() async throws {
        let gate = GatedBuilder()
        let (runner, _, _) = try makeRunner([tools(build("b"), write("w")), done], builder: gate)
        let task = Task { await runner.run(prompt: "p") }
        while !gate.isWaiting { await Task.yield() }
        task.cancel()
        gate.release(.succeeded)
        await task.value
        #expect(runner.phase == .finished(.cancelled))
        let answers = results(runner.messages.last)
        #expect(answers.map(\.id) == ["b", "w"])
        #expect(!answers[0].isError && answers[0].text == "Build succeeded.")
        #expect(answers[1].isError && answers[1].text == notRun)
        #expect(isValidThread(runner.messages))
    }

    @Test func anUnavailableBuildClosesTheThread() async throws {
        let (runner, _, _) = try makeRunner([tools(build("b"), write("w"))], builds: [.unavailable("busy")])
        await runner.run(prompt: "p")
        #expect(runner.phase == .finished(.buildUnavailable("busy")))
        #expect(results(runner.messages.last).map(\.id) == ["b", "w"])
        #expect(isValidThread(runner.messages))
    }

    @Test func aRefusedTurnIsDroppedButThePromptStays() async throws {
        let (runner, _, _) = try makeRunner([turn(.refusal(category: "x"), [.text("no")])])
        await runner.run(messages: [user("p")], prompt: "p")
        #expect(runner.phase == .finished(.refused(category: "x")))
        #expect(runner.messages == [user("p")])
    }

    @Test func aCutOffTurnWithoutAToolCallIsDropped() async throws {
        let (runner, _, _) = try makeRunner([turn(.maxTokens, [.text("partial"), .opaque(.object(["type": .string("thinking")]))])])
        await runner.run(messages: [user("p")], prompt: "p")
        #expect(runner.phase == .finished(.apiError("output cut off")))
        #expect(runner.messages == [user("p")])
    }

    @Test func aFinishedRunKeepsItsFinalAssistantMessage() async throws {
        let (runner, _, _) = try makeRunner([tools(build("b")), done])
        await runner.run(prompt: "p")
        #expect(runner.messages.last == AgentMessage(role: .assistant, content: [.text("Done.")]))
        #expect(isValidThread(runner.messages))
    }

    @Test func checkpointsFireAfterEachToolRoundAndAtFinishAndAreAllValid() async throws {
        let (runner, _, checkpoints) = try makeRunner([tools(write("w")), tools(build("b")), done])
        await runner.run(prompt: "p")
        let snapshots = checkpoints.snapshots
        #expect(snapshots.map(\.count) == [3, 5, 6])
        #expect(snapshots.allSatisfy(isValidThread))
        #expect(snapshots.last == runner.messages)
    }

    @Test func theFinalCheckpointComesAfterTheCloseStep() async throws {
        let fail = AgentBuildResult.failed([compileError])
        let (runner, _, checkpoints) = try makeRunner(
            [tools(build("1")), tools(build("2")), tools(build("3")), tools(build("4"), write("w9"))],
            builds: [fail, fail, fail, fail])
        await runner.run(prompt: "p")
        let snapshots = checkpoints.snapshots
        #expect(snapshots.allSatisfy(isValidThread))
        #expect(snapshots.last == runner.messages)
        #expect(results(snapshots.last?.last).map(\.id) == ["4", "w9"])
    }

    @Test func capsCountPerRunNotPerThread() async throws {
        var thread: [AgentMessage] = []
        for i in 0..<39 { thread += [user("u\(i)"), assistant("a\(i)")] }
        thread.append(user("now"))
        let (runner, backend, _) = try makeRunner(Array(repeating: tools(call("t", "list_files", "{}")), count: 45))
        await runner.run(messages: thread, prompt: "now")
        #expect(runner.phase == .finished(.turnLimit))
        #expect(backend.requests.count == 40)
        #expect(isValidThread(runner.messages))
    }

    @Test func aThinkingSignatureRejectionWithThinkingBlocksInTheThreadMeansStartANewChat() async throws {
        let body = #"{"error":{"message":"messages.1.content.0: Invalid `signature` in `thinking` block"}}"#
        let (runner, _, _) = try makeRunner([.failure(AgentError.http(status: 400, body: body))])
        let thinking = JSONValue.object(["type": .string("thinking"), "signature": .string("s")])
        await runner.run(messages: [user("a"), AgentMessage(role: .assistant, content: [.opaque(thinking), .text("b")]), user("c")],
                         prompt: "c")
        #expect(runner.phase == .finished(.newChatNeeded(detail: "messages.1.content.0: Invalid `signature` in `thinking` block")))
        #expect(runner.makeRecord().outcome == "new_chat_needed")
        #expect(runner.makeRecord().outcomeDetail == "messages.1.content.0: Invalid `signature` in `thinking` block")
    }

    @Test func otherBadRequestsStayApiErrorsAndSoDoesTheSameBodyOnAFreshRun() async throws {
        let body = "Invalid `signature` in `thinking` block"
        let (fresh, _, _) = try makeRunner([.failure(AgentError.http(status: 400, body: body))])
        await fresh.run(prompt: "p")
        #expect(fresh.phase == .finished(.apiError(body)))
        let (seeded, _, _) = try makeRunner([.failure(AgentError.http(status: 400, body: "bad tool schema"))])
        await seeded.run(messages: [user("a"), assistant("b"), user("c")], prompt: "c")
        #expect(seeded.phase == .finished(.apiError("bad tool schema")))
        // Earlier history alone isn't enough: with no thinking block in what was sent, the error is just an error.
        let (noThinking, _, _) = try makeRunner([.failure(AgentError.http(status: 400, body: body))])
        await noThinking.run(messages: [user("a"), assistant("b"), user("c")], prompt: "c")
        #expect(noThinking.phase == .finished(.apiError(body)))
    }
}
