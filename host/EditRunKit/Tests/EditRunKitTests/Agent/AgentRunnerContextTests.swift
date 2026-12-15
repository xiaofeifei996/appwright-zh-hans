import Testing
import Foundation
@testable import EditRunKit

private struct StubBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let thinking = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"c2ln"}"#))
private let window = AgentModel.opus.contextWindow

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ body: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":\#(JSONValue.string(body).serialized())}"#)
}
/// A turn whose prompt measured `percent` of the window (all of it fresh input), plus `output` tokens.
private func turn(_ percent: Int, _ stop: StopReason, _ content: ContentBlock..., output: Int = 0) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: [thinking] + content, stopReason: stop,
                    usage: TokenUsage(input: window * percent / 100, output: output), servedModel: "claude-opus-5-5"))
}

@MainActor
private func run(_ steps: [ScriptedBackend.Step]) async throws -> (AgentRunner, ScriptedBackend) {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ContextGuard-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let backend = ScriptedBackend(steps)
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true })
    let runner = AgentRunner(backend: backend, executor: executor, model: .opus)
    await runner.run(prompt: "make it")
    return (runner, backend)
}

private func writtenBodies(_ messages: [AgentMessage]) -> [String] {
    messages.flatMap(\.content).compactMap { block in
        if case .toolUse(_, "write_file", let input, _) = block { input?["contents"]?.stringValue } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerContextTests {
    @Test func aModelThatCantSeeImagesIsToldSoInTheSystemPromptAndOthersAreNot() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ImagesLine-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true })
        let prefix = AgentPrefix.current(webSearch: false)
        func firstSystem(_ model: AgentModel) async -> String? {
            let backend = ScriptedBackend([.turn(AgentTurn(content: [.text("hi")], stopReason: .endTurn, usage: TokenUsage(),
                                                           servedModel: model.id))])
            let runner = AgentRunner(backend: backend, executor: executor, model: model, prefix: prefix)
            await runner.run(prompt: "hello")
            return backend.requests.first?.system
        }
        let blind = ModelMetadataTable.resolve(provider: .custom, id: "text-only")
        #expect(await firstSystem(blind) == prefix.system + AgentRunner.noImagesLine)
        #expect(await firstSystem(.opus) == prefix.system)
    }

    @Test func aModelWithNoKnownWindowGetsTheDefaultGuard() throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ContextGuard-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true })
        let unknown = ModelMetadataTable.resolve(provider: .custom, id: "local-model")
        let runner = AgentRunner(backend: ScriptedBackend([]), executor: executor, model: unknown)
        let measured = ModelMetadataTable.defaultContextWindow * 81 / 100
        let turn = AgentTurn(content: [], stopReason: .toolUse, usage: TokenUsage(input: measured), servedModel: "local-model")
        #expect(runner.guardDecision(for: turn) == .trim)
        let opus = AgentRunner(backend: ScriptedBackend([]), executor: executor, model: .opus)
        #expect(opus.guardDecision(for: turn) == .none)
    }

    /// Writes v1 and v2, builds at `buildPercent`, then ends at `endPercent` after one more turn at `nextPercent`.
    private func steps(buildPercent: Int, nextPercent: Int = 10, buildOutput: Int = 0) -> [ScriptedBackend.Step] {
        [turn(10, .toolUse, write("w1", "v1\n")),
         turn(10, .toolUse, write("w2", "v2\n")),
         turn(buildPercent, .toolUse, call("b1", "build", "{}"), output: buildOutput),
         turn(nextPercent, .toolUse, call("l1", "list_files", "{}")),
         turn(10, .endTurn, .text("Done."))]
    }

    @Test func belowEightyPercentNothingIsTrimmed() async throws {
        let (runner, backend) = try await run(steps(buildPercent: 79))
        #expect(runner.outcome == .succeeded(launched: true))
        let last = try #require(backend.requests.last).messages
        #expect(writtenBodies(last) == ["v1\n", "v2\n"])
        #expect(last.containsThinking)
    }

    @Test func pastEightyPercentTheNextTurnTrimsOnceAndTheBoundaryNeverMoves() async throws {
        let (runner, backend) = try await run(steps(buildPercent: 81, nextPercent: 85))
        #expect(runner.outcome == .succeeded(launched: true))
        let requests = backend.requests
        #expect(requests.count == 5)
        // Turn 4 is the first request after the guard fired: the superseded v1 is a stub, v2 stays.
        #expect(writtenBodies(requests[3].messages) == ["[wrote ContentView.swift, 1 line]", "v2\n"])
        // The build turn (index 5) is the boundary. Its thinking was signed against the untrimmed history, so the
        // prefix check (plan D1) would reject it once earlier messages are stubbed: it goes too (a leading run), its
        // tool call stays. Turn 4's own thinking (index 7) is sent on turn 5.
        #expect(!requests[3].messages.containsThinking)
        #expect(requests[3].messages[5].content == runner.messages[5].content.filter { !ThinkingHistoryStripper.isThinking($0) })
        #expect(requests[4].messages[7].content.contains(where: ThinkingHistoryStripper.isThinking))
        // Turn 5 measured 85% too, but the trim happens once: turn 4's messages are an exact prefix of turn 5's.
        #expect(Array(requests[4].messages.prefix(requests[3].messages.count)) == requests[3].messages)
        // The stored thread keeps everything.
        #expect(writtenBodies(runner.messages) == ["v1\n", "v2\n"])
        #expect(Array(runner.messages.prefix(5)).containsThinking)
    }

    @Test func theTurnThatFiresTheGuardSendsItsToolCallWithoutItsThinking() async throws {
        // Why: the trim stubs earlier messages, and the API's prefix check (plan D1) invalidates every thinking block
        // after a changed message, so the trigger turn's thinking (signed against the untrimmed history) must go.
        let (runner, backend) = try await run(steps(buildPercent: 81))
        let build = call("b1", "build", "{}")
        let fired = try #require(runner.messages.first { $0.content.contains(build) })
        #expect(fired.content.contains(where: ThinkingHistoryStripper.isThinking), "the stored thread keeps it")
        let sent = try #require(backend.requests[3].messages.first { $0.content.contains(build) })
        #expect(sent.content == [build])
    }

    @Test func outputTokensCountTowardTheThreshold() async throws {
        let (_, backend) = try await run(steps(buildPercent: 70, buildOutput: window * 11 / 100))
        #expect(writtenBodies(try #require(backend.requests.last).messages).first == "[wrote ContentView.swift, 1 line]")
    }

    @Test func stillAboveNinetyFivePercentAfterTheTrimEndsTheChat() async throws {
        // 50% then a jump to 96%: the guard trims first, and only the next measurement can end the request.
        let (runner, backend) = try await run(steps(buildPercent: 96, nextPercent: 96))
        #expect(runner.outcome == .contextFull)
        #expect(backend.requests.count == 4)
        #expect(runner.messages.last?.role == .user, "the thread stays valid to continue")
        #expect(AgentRunner.describe(.contextFull).label == "context_full")
    }

    @Test func aClosingTurnPastNinetyFivePercentStillFinishes() async throws {
        // The guard fired on the build; the summary turn measures 96% but sends nothing more, so the request succeeds.
        let (runner, _) = try await run([turn(10, .toolUse, write("w1", "v1\n")),
                                         turn(81, .toolUse, call("b1", "build", "{}")),
                                         turn(96, .endTurn, .text("Done."))])
        #expect(runner.outcome == .succeeded(launched: true))
        #expect(runner.messages.last?.content.contains(.text("Done.")) == true)
    }

    @Test func aThinkingDropOnTheTurnThatEndsTheChatIsStillRemembered() async throws {
        let dropped = ScriptedBackend.Step.turn(AgentTurn(
            content: [call("l1", "list_files", "{}")], stopReason: .toolUse,
            usage: TokenUsage(input: window * 96 / 100), servedModel: "claude-opus-5-5", thinkingDrop: ThinkingDrop()))
        let (runner, _) = try await run([turn(81, .toolUse, write("w1", "v1\n")), dropped])
        #expect(runner.outcome == .contextFull)
        #expect(runner.dropsMismatchedThinking)
    }

    @Test func aPromptTooLongRejectionEndsTheChatTheSameWay() {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long: 1000123 tokens > 1000000 maximum"}}"#
        #expect(AgentRunner.outcome(for: AgentError.http(status: 400, body: body), continuing: true) == .contextFull)
    }

    @Test func theCardSaysWhatHappenedAndOffersANewChat() {
        let summary = AgentOutcomeSummary(.contextFull, caps: .init())
        #expect(summary.message == "This chat is too long to continue. Start a new chat to keep working on this project.")
        #expect(summary.offersNewChat)
        #expect(AgentOutcomeSummary(.newChatNeeded(detail: nil), caps: .init()).offersNewChat)
        #expect(!AgentOutcomeSummary(.apiError("x"), caps: .init()).offersNewChat)
    }
}
