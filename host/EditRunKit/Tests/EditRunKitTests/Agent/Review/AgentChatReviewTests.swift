import Testing
import Foundation
@testable import EditRunKit

private final class OKBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func turn(_ blocks: [ContentBlock], _ stop: StopReason = .toolUse, usage: TokenUsage = TokenUsage(input: 10, output: 5)) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop, usage: usage, servedModel: "claude-sonnet-5-5"))
}
private func say(_ text: String) -> ScriptedBackend.Step { turn([.text(text)], .endTurn) }
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
/// An agent request that rewrites ContentView.swift, builds and replies.
private func edit(_ contents: String, reply: String) -> [ScriptedBackend.Step] {
    [turn([call("w", "write_file", #"{"name":"ContentView.swift","contents":"\#(contents)"}"#)]),
     turn([call("b", "build", "{}")]), say(reply)]
}
private let finding = #"{"severity":"high","file":"ContentView.swift","line":1,"problem":"It is wrong.","fix":"Make it right."}"#
private func report(_ findings: String = "[\(finding)]", usage: TokenUsage = TokenUsage(input: 1_000, output: 100)) -> ScriptedBackend.Step {
    turn([call("rep", "report_findings", #"{"findings":\#(findings)}"#)], usage: usage)
}
private let model = "claude-sonnet-5-5"

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatReviewTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }

    func chat(_ steps: [ScriptedBackend.Step]) -> (AgentChat, ScriptedBackend) {
        let backend = ScriptedBackend(steps)
        return (AgentChat(store: store, projectID: project.id, builder: OKBuilder(), isKnownSymbol: { _ in true },
                          backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 9_000) }), backend)
    }
}

private func texts(_ message: AgentMessage) -> String {
    message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
}

@MainActor @Suite struct AgentChatReviewTests {
    @Test func theReviewSeesTheIntentAndTheDiffButNoChatHistory() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat(edit("// v2", reply: "UNIQUE-REPLY-ONE") + edit("// v3", reply: "Done two.") + [report()])
        try await chat.send("UNIQUE-PROMPT-ONE", model: model)
        try await chat.send("Make it three", model: model)
        let agentRequests = backend.requests.count
        _ = try await chat.review(requestIndex: 1)

        let request = backend.requests[agentRequests]
        #expect(request.messages.count == 1)
        let sent = texts(request.messages[0])
        #expect(sent.contains("Make it three") && sent.contains("-// v2") && sent.contains("+// v3"))
        #expect(!sent.contains("UNIQUE-PROMPT-ONE") && !sent.contains("UNIQUE-REPLY-ONE"))
        #expect(request.system == AgentReviewer.system)
    }

    @Test func aReviewIsKeptWithTheRequestAndSurvivesAReopen() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [report()])
        try await chat.send("Change it", model: model)
        let review = try await chat.review(requestIndex: 0)
        #expect(review.findings.count == 1 && chat.thread?.requests[0].review == review)

        let (reopened, _) = rig.chat([])
        try reopened.load()
        #expect(reopened.thread?.requests[0].review == review)
    }

    @Test func sendingUndoingAndStartingANewChatWaitWhileAReviewRuns() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [.hang])
        try await chat.send("Change it", model: model)
        let task = Task { try await chat.review(requestIndex: 0) }
        while !chat.isReviewing { await Task.yield() }

        await #expect(throws: AgentChatError.busy) { try await chat.send("More", model: model) }
        await #expect(throws: AgentChatError.busy) { try chat.newChat(model: model) }
        await #expect(throws: AgentChatError.busy) { _ = try await chat.review(requestIndex: 0) }
        #expect(try chat.undo() == false)
        #expect(!chat.canUndo && !chat.canRetry)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!chat.isReviewing && chat.canUndo)
    }

    @Test func aReviewCannotStartWhileARequestRuns() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [.hang])
        try await chat.send("Change it", model: model)
        let running = Task { try await chat.send("Again", model: model) }
        while !chat.isRunning { await Task.yield() }
        await #expect(throws: AgentChatError.busy) { _ = try await chat.review(requestIndex: 0) }
        running.cancel()
        _ = try? await running.value
    }

    @Test func reviewingAgainReplacesTheOldReview() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [report(), report("[]")])
        try await chat.send("Change it", model: model)
        _ = try await chat.review(requestIndex: 0)
        let first = try #require(chat.thread?.requests[0].review)
        let second = try await chat.review(requestIndex: 0)
        #expect(second.findings.isEmpty && chat.thread?.requests[0].review == second)
        // The replaced review's cost still counts toward the chat total.
        #expect(chat.thread?.requests[0].replacedReviewCostUSD == first.costUSD)
    }

    @Test func aFailedOrCancelledReviewKeepsTheOldOneAndCountsNothing() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [report(), .failure(AgentError.http(status: 500, body: "x"))])
        try await chat.send("Change it", model: model)
        let first = try await chat.review(requestIndex: 0)
        let before = chat.thread
        await #expect(throws: AgentError.http(status: 500, body: "x")) { _ = try await chat.review(requestIndex: 0) }
        #expect(chat.thread?.requests[0].review == first && chat.thread == before && !chat.isReviewing)
    }

    @Test func theLiveReviewCostIsVisibleWhileTheReviewRunsAndClearedAfter() async throws {
        let rig = try Rig()
        let readTurn = turn([call("1", "read_file", #"{"name":"ContentView.swift"}"#)], usage: TokenUsage(input: 1_000, output: 100))
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [readTurn, .hang])
        try await chat.send("Change it", model: model)
        #expect(chat.reviewLiveCost == nil)
        let reviewing = Task { try await chat.review(requestIndex: 0) }
        while chat.reviewLiveCost == nil { await Task.yield() }
        let live = try #require(chat.reviewLiveCost)
        let stored = ChatCostTotal(thread: chat.thread)
        #expect(live.knownUSD > 0 && !live.isUnknown)
        #expect(abs(ChatCostTotal(thread: chat.thread, live: live).knownUSD - (stored.knownUSD + live.knownUSD)) < 1e-12)
        reviewing.cancel()
        _ = try? await reviewing.value
        #expect(chat.reviewLiveCost == nil)
    }

    @Test func theChatTotalIncludesReviewCost() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [report()])
        try await chat.send("Change it", model: model)
        let requestsOnly = ChatCostTotal(thread: try #require(chat.thread)).knownUSD
        let review = try await chat.review(requestIndex: 0)
        let total = ChatCostTotal(thread: try #require(chat.thread)).knownUSD
        #expect(abs(total - (requestsOnly + (review.costUSD ?? 0))) < 1e-12 && (review.costUSD ?? 0) > 0)
    }

    @Test func retryingAFailedRequestKeepsTheCostOfItsReview() async throws {
        let rig = try Rig()
        let apiError = AgentError.http(status: 500, body: "x")
        let (chat, _) = rig.chat([turn([call("w", "write_file", #"{"name":"ContentView.swift","contents":"// v2"}"#)]),
                                  turn([call("b", "build", "{}")]), .failure(apiError), report(), say("Done.")])
        try await chat.send("Change it", model: model)
        #expect(chat.thread?.failedRequest != nil)
        let review = try await chat.review(requestIndex: 0)
        let reviewCost = try #require(review.costUSD)
        let retried = try await chat.retryFailed()
        #expect(retried.review == nil && abs((retried.replacedReviewCostUSD ?? 0) - reviewCost) < 1e-12)
        let total = ChatCostTotal(thread: try #require(chat.thread))
        #expect(abs(total.knownUSD - ((retried.costUSD ?? 0) + reviewCost)) < 1e-12 && !total.isPartial)
    }

    @Test func onlyRequestsWithSavedStatesAreReviewable() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat(edit("// v2", reply: "Done.") + [say("Fine.")] + edit("// v3", reply: "Done."))
        try await chat.send("Change it", model: model)
        try await chat.send("Is it fine?", model: model)
        try await chat.send("Change it again", model: model)
        #expect(chat.reviewableRequestIndexes() == [0, 2])
        try chat.undo()
        #expect(chat.reviewableRequestIndexes() == [0])
    }

    @Test func aRequestThatChangedNothingCannotBeReviewed() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([say("It is fine.")])
        try await chat.send("Is it fine?", model: model)
        await #expect(throws: AgentChatError.reviewUnavailable) { _ = try await chat.review(requestIndex: 0) }
    }

    @Test func reviewingAnOlderRequestReadsThatRequestsOwnEndState() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat(edit("// first", reply: "One.") + edit("// second", reply: "Two.") + [
            turn([call("r", "read_file", #"{"name":"ContentView.swift"}"#)]), report()])
        try await chat.send("One", model: model)
        try await chat.send("Two", model: model)
        let n = backend.requests.count
        _ = try await chat.review(requestIndex: 0)

        // The reviewer's read of request 0 returns request 0's end state, not the project as it is now.
        let result = backend.requests[n + 1].messages.last?.content.first
        #expect(result == .toolResult(toolUseID: "r", text: "// first", isError: false))
    }
}
