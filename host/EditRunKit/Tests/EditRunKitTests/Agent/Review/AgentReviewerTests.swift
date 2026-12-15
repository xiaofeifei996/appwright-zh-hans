import Testing
import Foundation
@testable import EditRunKit

private func turn(_ blocks: [ContentBlock], _ stop: StopReason = .toolUse, usage: TokenUsage = TokenUsage(input: 100, output: 10),
                  served: String = "claude-sonnet-5-5") -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop, usage: usage, servedModel: served))
}
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func report(_ id: String = "r", findings: String = "[]") -> ScriptedBackend.Step {
    turn([call(id, "report_findings", #"{"findings":\#(findings)}"#)])
}
private let sources = AgentSnapshotStore.Sources(order: ["A.swift"], files: ["A.swift": "let a = 1\n"])
private let finding = #"{"severity":"high","file":"A.swift","line":1,"problem":"Wrong.","fix":"Right."}"#

@Suite struct AgentReviewerTests {
    private func run(_ steps: [ScriptedBackend.Step], model: String = "claude-sonnet-5-5") async throws -> (AgentReview, ScriptedBackend) {
        let backend = ScriptedBackend(steps)
        let reviewer = AgentReviewer(backend: backend, clock: { Date(timeIntervalSince1970: 1_000) })
        return (try await reviewer.run(input: "INPUT", sources: sources, model: ModelMetadataTable.resolve(provider: .anthropic, id: model)), backend)
    }

    @Test func theFirstRequestIsOneUserMessageWithTheReviewerPromptAndOnlyReviewerTools() async throws {
        let (_, backend) = try await run([report()])
        let request = try #require(backend.requests.first)
        #expect(request.messages == [AgentMessage(role: .user, content: [.text("INPUT")])])
        #expect(request.system == AgentReviewer.system)
        #expect(Set(request.tools.map(\.name)) == ["list_files", "read_file", "grep_files", "report_findings"])
    }

    @Test func aReadThenAReportReturnsFindingsWithUsageAndCostSummedOverBothTurns() async throws {
        let (review, backend) = try await run([
            turn([call("1", "read_file", #"{"name":"A.swift"}"#)], usage: TokenUsage(input: 100, output: 10)),
            turn([call("2", "report_findings", #"{"findings":[\#(finding)]}"#)], usage: TokenUsage(input: 200, output: 20)),
        ])
        #expect(review.findings.map(\.problem) == ["Wrong."])
        #expect(review.usage == TokenUsage(input: 300, output: 30))
        let expected = Pricing.cost(TokenUsage(input: 300, output: 30), prices: AgentModel.sonnet.prices)
        #expect(review.costUSD != nil && abs(review.costUSD! - expected!) < 1e-12)
        #expect(review.model == "claude-sonnet-5-5" && review.reviewedAt == Date(timeIntervalSince1970: 1_000))
        // The file read came back as a tool result in the second request.
        let results = backend.requests[1].messages.last?.content ?? []
        #expect(results == [.toolResult(toolUseID: "1", text: "let a = 1\n", isError: false)])
    }

    @Test func aWriteAttemptGetsAnErrorResultAndTheReviewGoesOn() async throws {
        let (review, backend) = try await run([
            turn([call("1", "write_file", #"{"name":"A.swift","contents":"x"}"#)]), report(),
        ])
        #expect(review.findings.isEmpty)
        guard case .toolResult(_, let text, let isError, _, _)? = backend.requests[1].messages.last?.content.first else {
            Issue.record("no result"); return
        }
        #expect(isError && text.contains("not available in review"))
    }

    @Test func aTextOnlyEndIsNudgedOnceThenReports() async throws {
        let (review, backend) = try await run([turn([.text("Looks fine.")], .endTurn), report(findings: "[\(finding)]")])
        #expect(review.findings.count == 1)
        let nudge = backend.requests[1].messages.last?.content
        #expect(nudge?.contains { if case .text(let t) = $0 { t.contains("report_findings") } else { false } } == true)
    }

    @Test func aSecondTextOnlyEndIsIncomplete() async throws {
        let backend = ScriptedBackend([turn([.text("a")], .endTurn), turn([.text("b")], .endTurn)])
        await #expect(throws: AgentReviewError.incomplete) {
            try await AgentReviewer(backend: backend).run(input: "I", sources: sources, model: .sonnet)
        }
    }

    @Test func aMalformedReportGetsAnErrorResultAndASecondChance() async throws {
        let (review, backend) = try await run([report(findings: #"[{"severity":"nope"}]"#), report("r2", findings: "[\(finding)]")])
        #expect(review.findings.count == 1)
        guard case .toolResult(_, let text, let isError, _, _)? = backend.requests[1].messages.last?.content.first else {
            Issue.record("no result"); return
        }
        #expect(isError && text.contains("severity"))
    }

    @Test func sixTurnsWithoutAReportIsIncompleteAndTheFifthIsToldToReportNow() async throws {
        let read = turn([call("x", "list_files", "{}")])
        let backend = ScriptedBackend(Array(repeating: read, count: AgentReviewer.maxTurns))
        await #expect(throws: AgentReviewError.incomplete) {
            try await AgentReviewer(backend: backend).run(input: "I", sources: sources, model: .sonnet)
        }
        #expect(backend.requests.count == AgentReviewer.maxTurns)
        func said(_ r: ScriptedBackend.Request) -> Bool {
            r.messages.last?.content.contains { if case .text(let t) = $0 { t.contains("report_findings now") } else { false } } == true
        }
        #expect(!said(backend.requests[AgentReviewer.maxTurns - 2]) && said(backend.requests[AgentReviewer.maxTurns - 1]))
    }

    @Test func cancellingMidTurnThrowsCancellation() async throws {
        let backend = ScriptedBackend([.hang])
        let task = Task { try await AgentReviewer(backend: backend).run(input: "I", sources: sources, model: .sonnet) }
        while backend.requests.isEmpty { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func anUnpricedModelLeavesCostNil() async throws {
        let (review, _) = try await run([turn([call("r", "report_findings", #"{"findings":[]}"#)], served: "some-other-model")],
                                        model: "some-other-model")
        #expect(review.costUSD == nil && review.usage.input == 100)
    }

    @Test func aBackendFailureSurfaces() async throws {
        let backend = ScriptedBackend([.failure(AgentError.http(status: 500, body: "x"))])
        await #expect(throws: AgentError.http(status: 500, body: "x")) {
            try await AgentReviewer(backend: backend).run(input: "I", sources: sources, model: .sonnet)
        }
    }

    // MARK: Live cost (the header total adds it while the review runs)

    private final class CostLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [ChatCostTotal.Live] = []
        func add(_ live: ChatCostTotal.Live) { lock.lock(); items.append(live); lock.unlock() }
        var all: [ChatCostTotal.Live] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private func liveCosts(_ steps: [ScriptedBackend.Step], model: AgentModel) async throws -> [ChatCostTotal.Live] {
        let log = CostLog()
        _ = try await AgentReviewer(backend: ScriptedBackend(steps))
            .run(input: "I", sources: sources, model: model, onCost: { log.add($0) })
        return log.all
    }

    @Test func eachTurnReportsTheCostSoFar() async throws {
        let live = try await liveCosts([
            turn([call("1", "read_file", #"{"name":"A.swift"}"#)], usage: TokenUsage(input: 100, output: 10)),
            turn([call("2", "report_findings", #"{"findings":[]}"#)], usage: TokenUsage(input: 200, output: 20)),
        ], model: .sonnet)
        let first = try #require(Pricing.cost(TokenUsage(input: 100, output: 10), prices: AgentModel.sonnet.prices))
        let both = try #require(Pricing.cost(TokenUsage(input: 300, output: 30), prices: AgentModel.sonnet.prices))
        #expect(live.count == 2 && abs(live[0].knownUSD - first) < 1e-12 && abs(live[1].knownUSD - both) < 1e-12)
        #expect(live.allSatisfy { !$0.isUnknown })
    }

    @Test func aTurnOnAModelWithNoPricesMarksTheLiveCostUnknown() async throws {
        let model = ModelMetadataTable.resolve(provider: .anthropic, id: "some-other-model")
        let live = try await liveCosts([turn([call("r", "report_findings", #"{"findings":[]}"#)], served: "some-other-model")],
                                       model: model)
        #expect(live == [.init(knownUSD: 0, isUnknown: true)])
    }
}
