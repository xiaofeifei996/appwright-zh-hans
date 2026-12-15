import Testing
import Foundation
@testable import EditRunKit

private final class OKBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private let sonnet = "claude-sonnet-5-5"
private let t0 = Date(timeIntervalSince1970: 5_000)
private func turn(_ blocks: [ContentBlock], _ stop: StopReason = .toolUse, usage: TokenUsage) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop, usage: usage, servedModel: sonnet))
}
private let readCall = ContentBlock.toolUse(id: "r", name: "read_file", input: try? JSONValue.parse(#"{"name":"ContentView.swift"}"#),
                                            rawInput: #"{"name":"ContentView.swift"}"#)
private func cost(_ usage: TokenUsage) -> Double { Pricing.cost(usage, prices: AgentModel.sonnet.prices) ?? 0 }
private let firstUsage = TokenUsage(input: 1_000, output: 100)

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project
    var threadURL: URL { AgentChat.threadURL(store: store, projectID: project.id) }

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("CostFixTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }

    func chat(_ steps: [ScriptedBackend.Step]) -> (AgentChat, ScriptedBackend) {
        let backend = ScriptedBackend(steps)
        return (AgentChat(store: store, projectID: project.id, builder: OKBuilder(), isKnownSymbol: { _ in true },
                          backend: { _ in backend }, clock: { t0 }), backend)
    }

    /// A thread whose first request was cut short after one assistant message.
    func seedInterrupted(knownCostUSD: Double?, hasUnpricedTurn: Bool?) throws {
        var thread = AgentThread.new(model: sonnet)
        thread.messages = [AgentMessage(role: .user, content: [.text("make a counter")]),
                           AgentMessage(role: .assistant, content: [.text("On it.")])]
        thread.nextSnapshot = 1
        thread.openRequest = AgentOpenRequest(index: 0, prompt: "make a counter", firstMessageIndex: 0, startedAt: t0,
                                              knownCostUSD: knownCostUSD, hasUnpricedTurn: hasUnpricedTurn)
        try AgentChat.write(thread, to: threadURL)
    }
}

/// Waits (bounded) for `condition`, yielding so the chat's own task runs.
@MainActor private func wait(until condition: () -> Bool) async {
    for _ in 0..<50_000 where !condition() { await Task.yield() }
}

@MainActor @Suite struct ContinueInterruptedCostTests {
    private let finish = turn([.text("Done.")], .endTurn, usage: firstUsage)

    @Test func continuingKeepsTheCostTheInterruptedRequestHadAlreadySpent() async throws {
        let rig = try Rig()
        try rig.seedInterrupted(knownCostUSD: 0.12, hasUnpricedTurn: false)
        let (chat, _) = rig.chat([finish])
        try chat.load()
        let summary = try #require(try await chat.continueInterrupted())
        #expect(abs((summary.costUSD ?? 0) - (0.12 + cost(firstUsage))) < 1e-9)
    }

    @Test func continuingARequestWithNoSavedCostCountsItsEarlierSpendAsUnknown() async throws {
        let rig = try Rig()
        try rig.seedInterrupted(knownCostUSD: nil, hasUnpricedTurn: nil)
        let (chat, _) = rig.chat([finish])
        try chat.load()
        let summary = try #require(try await chat.continueInterrupted())
        #expect(summary.costUSD == nil)
    }
}

@MainActor @Suite struct CheckpointCostTests {
    @Test func theOpenRequestTracksTheCostAtEachCheckpoint() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([turn([readCall], usage: firstUsage), .hang])
        let running = Task { try await chat.send("Look at it", model: sonnet) }
        await wait(until: { chat.thread?.openRequest?.knownCostUSD != nil })
        let open = try #require(chat.thread?.openRequest)
        #expect(abs((open.knownCostUSD ?? 0) - cost(firstUsage)) < 1e-9 && open.hasUnpricedTurn == false)

        // A kill here leaves a summary that carries that cost.
        let abandoned = try #require(chat.thread?.abandoning(open).requests.last)
        #expect(abandoned.outcome == "interrupted" && abs((abandoned.costUSD ?? 0) - cost(firstUsage)) < 1e-9)
        running.cancel()
        _ = try? await running.value
    }
}

@MainActor @Suite struct LiveCostTests {
    @Test func theFinishedRunnerAddsNothingToTheTotal() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([turn([.text("Done.")], .endTurn, usage: firstUsage)])
        try await chat.send("Hi", model: sonnet)
        #expect(chat.currentRunner != nil && chat.liveCost == nil)
    }

    @Test func aRunningRequestReportsItsRunnersCost() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([turn([readCall], usage: firstUsage), .hang])
        let running = Task { try await chat.send("Look at it", model: sonnet) }
        await wait(until: { (chat.currentRunner?.liveCost.knownUSD ?? 0) > 0 })
        #expect(chat.isRunning && chat.liveCost == chat.currentRunner?.liveCost)
        running.cancel()
        _ = try? await running.value
        #expect(chat.liveCost == nil)
    }
}

@Suite struct PendingAndInterruptedCostTests {
    private func request(cost: Double) -> AgentRequestSummary {
        AgentRequestSummary(index: 0, prompt: "p", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
                            usage: TokenUsage(), costUSD: cost, filesChanged: [], log: [], startedAt: t0, wallTimeSeconds: 0)
    }
    private func pending(cost: Double, unpriced: Bool = false) -> AgentPendingRequest {
        AgentPendingRequest(index: 1, prompt: "q", firstMessageIndex: 2, startedAt: t0,
                            progress: .init(knownCostUSD: cost, hasUnpricedTurn: unpriced))
    }
    private func open(cost: Double?, index: Int = 1) -> AgentOpenRequest {
        AgentOpenRequest(index: index, prompt: "q", firstMessageIndex: 2, startedAt: t0, knownCostUSD: cost, hasUnpricedTurn: false)
    }
    private func thread(pending: AgentPendingRequest? = nil, open: AgentOpenRequest? = nil) -> AgentThread {
        AgentThread(model: sonnet, requests: [request(cost: 0.10)], pendingRequest: pending, openRequest: open)
    }

    @Test func aRequestWaitingOnTheUserCountsItsSavedCost() {
        let total = ChatCostTotal(thread: thread(pending: pending(cost: 0.20)))
        #expect(abs(total.knownUSD - 0.30) < 1e-12 && !total.isPartial)
    }

    @Test func aWaitingRequestWithAnUnpricedTurnIsPartial() {
        #expect(ChatCostTotal(thread: thread(pending: pending(cost: 0.20, unpriced: true))).isPartial)
    }

    @Test func aLiveRunnerReplacesTheSavedPendingCost() {
        let total = ChatCostTotal(thread: thread(pending: pending(cost: 0.20)), live: .init(knownUSD: 0.25, isUnknown: false))
        #expect(abs(total.knownUSD - 0.35) < 1e-12)
    }

    @Test func anInterruptedRequestCountsItsKnownCostButMakesTheTotalPartial() {
        let total = ChatCostTotal(thread: thread(open: open(cost: 0.12)))
        #expect(abs(total.knownUSD - 0.22) < 1e-12 && total.isPartial)
    }

    @Test func anInterruptedRequestWithNoSavedCostIsPartial() {
        let total = ChatCostTotal(thread: thread(open: open(cost: nil)))
        #expect(abs(total.knownUSD - 0.10) < 1e-12 && total.isPartial)
    }

    @Test func aLeftoverOpenRecordForAFinishedRequestIsIgnored() {
        let total = ChatCostTotal(thread: thread(open: open(cost: 0.12, index: 0)))
        #expect(abs(total.knownUSD - 0.10) < 1e-12 && !total.isPartial)
    }

    @Test func aPendingRecordWinsOverTheOpenRecordKeptBesideIt() {
        let total = ChatCostTotal(thread: thread(pending: pending(cost: 0.20), open: open(cost: 0.12)))
        #expect(abs(total.knownUSD - 0.30) < 1e-12 && !total.isPartial)
    }
}
