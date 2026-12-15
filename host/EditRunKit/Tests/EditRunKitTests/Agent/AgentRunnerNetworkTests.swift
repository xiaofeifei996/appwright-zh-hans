import Testing
import Foundation
@testable import EditRunKit

private struct SucceedingBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func network(_ id: String, _ domain: String = "komga.local:25600") -> ContentBlock {
    call(id, "request_network_access", #"{"domain":"\#(domain)","reason":"Read your comics."}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

/// The tool results the model got back in request number `skipping` (0 is the first).
private func later(_ backend: ScriptedBackend, skipping: Int = 1) -> [(id: String, text: String, isError: Bool)] {
    results(backend.requests.dropFirst(skipping).first?.messages.last)
}

/// Answers every approval batch with `choice`, recording the batches it saw.
@MainActor
private final class Approver {
    private(set) var batches: [AgentQuestionBatch] = []
    let choice: String
    var onAllow: (String) -> Void = { _ in }
    init(_ choice: String) { self.choice = choice }
    var handler: AgentQuestionHandler {
        { [self] batch in
            batches.append(batch)
            if choice == RequestNetworkAccess.allow, let domain = batch.approval?.domain { onAllow(domain) }
            return batch.questions.map { AgentAnswer(questionID: $0.id, choice: choice) }
        }
    }
}

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], askUser: AgentQuestionHandler?, approved: [String] = [],
                        caps: AgentRunner.Caps = .init()) throws -> (AgentRunner, ScriptedBackend, ProjectStore, Project) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunnerNetwork-\(UUID().uuidString)")
    let store = ProjectStore(root: root)
    let project = try store.create(name: "T")
    for domain in approved { try store.approveDomain(domain, in: project.id) }
    let backend = ScriptedBackend(steps)
    let runner = AgentRunner(
        backend: backend,
        executor: ProjectToolExecutor(store: store, projectID: project.id, builder: SucceedingBuilder(), isKnownSymbol: { _ in true }),
        model: .opus, caps: caps, askUser: askUser)
    return (runner, backend, store, project)
}

@MainActor @Suite struct AgentRunnerNetworkTests {
    @Test func anUnapprovedDomainWaitsOnAnApprovalBatchAndAllowReturnsApproved() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, backend, _, _) = try makeRunner([tools(network("n1")), tools(call("b1", "build", "{}")), done],
                                                     askUser: approver.handler)
        await runner.run(prompt: "p")

        let batch = try #require(approver.batches.first)
        #expect(batch.toolUseID == "n1")
        #expect(batch.approval == NetworkApproval(domain: "komga.local:25600", reason: "Read your comics.", isLocal: true))
        let result = try #require(later(backend).first)
        #expect(result.id == "n1" && !result.isError && result.text.hasPrefix("approved"))
        #expect(runner.phase == .finished(.succeeded(launched: true)))
    }

    @Test func dontAllowReturnsDeniedAndTheRequestStillFinishes() async throws {
        let approver = Approver(RequestNetworkAccess.deny)
        let (runner, backend, _, _) = try makeRunner([tools(network("n1")), tools(call("b1", "build", "{}")), done],
                                                     askUser: approver.handler)
        await runner.run(prompt: "p")

        let result = try #require(later(backend).first)
        #expect(!result.isError && result.text.hasPrefix("denied") && result.text.contains("komga.local:25600"))
        #expect(runner.log.contains { $0.kind == .networkAccess(domain: "komga.local:25600", approved: false) })
    }

    @Test func anAlreadyApprovedDomainSkipsTheWait() async throws {
        let approver = Approver(RequestNetworkAccess.deny)
        let (runner, backend, _, _) = try makeRunner(
            [tools(network("n1", " Komga.Local:25600 ")), tools(call("b1", "build", "{}")), done],
            askUser: approver.handler, approved: ["komga.local:25600"])
        await runner.run(prompt: "p")

        #expect(approver.batches.isEmpty)
        let result = try #require(later(backend).first)
        #expect(result.text.hasPrefix("approved") && result.text.contains("already"))
        #expect(runner.log.contains { $0.kind == .networkAccess(domain: "komga.local:25600", approved: true) })
    }

    @Test func aDomainApprovedMidRequestIsNotAskedAgainOnceItIsSaved() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, _, store, project) = try makeRunner(
            [tools(network("n1")), tools(network("n2")), tools(call("b1", "build", "{}")), done], askUser: approver.handler)
        // The chat saves an approval when it delivers the answer; the runner only reads the list.
        approver.onAllow = { domain in _ = try? store.approveDomain(domain, in: project.id) }
        await runner.run(prompt: "p")
        #expect(approver.batches.count == 1)
    }

    @Test func anApprovalDoesNotUseUpAskRoundsOrQuestionRounds() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, _, _, _) = try makeRunner([tools(network("n1")), tools(call("b1", "build", "{}")), done],
                                               askUser: approver.handler)
        await runner.run(prompt: "p")
        #expect(runner.askRounds == 0)
        #expect(runner.questionRounds.isEmpty)
        #expect(runner.makeRecord().questions == nil)
    }

    @Test func theRecordListsEachRequestWithItsOutcome() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, _, _, _) = try makeRunner(
            [tools(network("n1", "a.com")), tools(network("n2", "b.com")), tools(call("b1", "build", "{}")), done],
            askUser: approver.handler, approved: ["b.com"])
        await runner.run(prompt: "p")
        #expect(runner.makeRecord().networkRequests == [NetworkRequestRecord(domain: "a.com", approved: true),
                                                        NetworkRequestRecord(domain: "b.com", approved: true)])
        let quiet = try makeRunner([tools(call("b1", "build", "{}")), done], askUser: nil).0
        await quiet.run(prompt: "p")
        #expect(quiet.makeRecord().networkRequests == nil)
    }

    @Test func withoutAHandlerTheCallErrorsAndTheModelBuildsWithoutTheNetwork() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(network("n1")), tools(call("b1", "build", "{}")), done], askUser: nil)
        await runner.run(prompt: "p")
        let result = try #require(later(backend).first)
        #expect(result.isError && result.text.contains("isn't available"))
    }

    @Test func aRequestMixedWithOtherToolsIsErroredWithoutAsking() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, backend, _, _) = try makeRunner(
            [tools(call("l1", "list_files", "{}"), network("n1")), tools(call("b1", "build", "{}")), done],
            askUser: approver.handler)
        await runner.run(prompt: "p")
        #expect(approver.batches.isEmpty)
        let rows = later(backend)
        #expect(rows.map(\.id) == ["l1", "n1"])
        #expect(rows[1].isError && rows[1].text.contains("only tool call"))
    }

    @Test func aBadDomainIsAToolErrorForTheModel() async throws {
        let approver = Approver(RequestNetworkAccess.allow)
        let (runner, backend, _, _) = try makeRunner(
            [tools(network("n1", "https://a.com/x")), tools(call("b1", "build", "{}")), done], askUser: approver.handler)
        await runner.run(prompt: "p")
        #expect(approver.batches.isEmpty)
        let result = try #require(later(backend).first)
        #expect(result.isError && result.text.contains("scheme"))
    }

    @Test func aRequestPastTheCapIsRefused() async throws {
        let approver = Approver(RequestNetworkAccess.deny)
        let cap = AgentRunner.Caps().maxNetworkRequests
        let steps = (0..<(cap + 1)).map { tools(network("n\($0)", "d\($0).com")) } + [tools(call("b1", "build", "{}")), done]
        let (runner, backend, _, _) = try makeRunner(steps, askUser: approver.handler)
        await runner.run(prompt: "p")
        #expect(approver.batches.count == cap)
        let last = try #require(later(backend, skipping: cap + 1).first)
        #expect(last.isError && last.text.contains("\(cap)"))
    }

    @Test func theFirstMessageListsTheApprovedDomains() async throws {
        let (runner, backend, _, _) = try makeRunner([tools(call("b1", "build", "{}")), done], askUser: nil, approved: ["a.com"])
        await runner.run(prompt: "p")
        let first = try #require(backend.requests.first?.messages.first)
        #expect(first.content.contains { if case .text(let t) = $0 { t.contains("Approved domains: a.com") } else { false } })
    }
}
