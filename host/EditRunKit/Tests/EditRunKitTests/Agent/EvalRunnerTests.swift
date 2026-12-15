import Testing
import Foundation
@testable import EditRunKit

private struct OKBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private final class FailingBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult {
        .failed([Diagnostic(file: "ContentView.swift", line: 1, column: 1, severity: .error, message: "boom")])
    }
}

private func steps(builds: Int, endTurn: Bool = true) -> [ScriptedBackend.Step] {
    let build = ContentBlock.toolUse(id: "b", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")
    let usage = TokenUsage(input: 1_000, output: 100)
    var out = Array(repeating: ScriptedBackend.Step.turn(
        AgentTurn(content: [build], stopReason: .toolUse, usage: usage, servedModel: "claude-haiku-5-5")), count: builds)
    if endTurn {
        out.append(.turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: usage,
                                   servedModel: "claude-haiku-5-5")))
    }
    return out
}

@MainActor
private func makeStore() -> ProjectStore {
    ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("EvalTests-\(UUID().uuidString)"))
}

@MainActor @Suite struct EvalRunnerTests {
    @Test func runsEveryPromptInOrderInItsOwnEvalProject() async {
        let store = makeStore()
        var finished: [(Int, String)] = []
        let eval = EvalRunner(prompts: ["a counter app", "a tip calculator"], store: store, model: .haiku,
                              makeBackend: { _ in ScriptedBackend(steps(builds: 1)) }, builder: OKBuilder(), isKnownSymbol: { _ in true },
                              onRunFinished: { index, project, _ in finished.append((index, project.name)); return "run-\(index)" })
        await eval.run()
        #expect(eval.state == .finished(.completed))
        #expect(eval.results.map(\.runFolder) == ["run-0", "run-1"])
        #expect(eval.results.map(\.prompt) == ["a counter app", "a tip calculator"])
        #expect(finished.map(\.0) == [0, 1])
        #expect(finished[0].1.hasPrefix("Eval 01 "))
        #expect(finished[1].1.hasPrefix("Eval 02 "))
        #expect(store.list().projects.count == 2)
    }

    @Test func eachResultRecordsCompiledAttemptsTurnsTokensAndCost() async {
        let eval = EvalRunner(prompts: ["ok", "broken"], store: makeStore(), model: .haiku,
                              makeBackend: { index in ScriptedBackend(steps(builds: index == 0 ? 1 : 4, endTurn: index == 0)) },
                              builder: SwitchingBuilder(), isKnownSymbol: { _ in true }, onRunFinished: { _, _, _ in nil })
        await eval.run()
        let ok = eval.results[0], broken = eval.results[1]
        #expect(ok.compiled && ok.buildAttempts == 1 && ok.turns == 2)
        #expect(ok.usage == TokenUsage(input: 2_000, output: 200))
        #expect(ok.costUSD != nil)
        #expect(!broken.compiled && broken.buildAttempts == 4)
        #expect(eval.summary.compiledCount == 1)
    }

    @Test func cancelStopsAfterTheCurrentPrompt() async {
        let store = makeStore()
        var eval: EvalRunner!
        eval = EvalRunner(prompts: ["one", "two", "three"], store: store, model: .haiku,
                          makeBackend: { index in
                              if index == 0 { eval.cancel() }  // the user taps Stop while the first app runs
                              return ScriptedBackend(steps(builds: 1))
                          }, builder: OKBuilder(), isKnownSymbol: { _ in true }, onRunFinished: { _, _, _ in nil })
        await eval.run()
        #expect(eval.state == .finished(.cancelled))
        #expect(eval.results.count == 1)
        #expect(eval.results[0].compiled)
        #expect(store.list().projects.count == 1)
    }

    @Test func aRejectedKeyStopsTheEvalBeforeTheNextPrompt() async {
        let store = makeStore()
        var backends: [Int] = []
        let eval = EvalRunner(prompts: ["one", "two", "three"], store: store, model: .haiku,
                              makeBackend: { index in
                                  backends.append(index)
                                  return ScriptedBackend([.failure(AgentError.unauthorized)])
                              }, builder: OKBuilder(), isKnownSymbol: { _ in true }, onRunFinished: { _, _, _ in nil })
        await eval.run()
        #expect(eval.state == .finished(.needsKey))
        #expect(backends == [0])
        #expect(eval.results.count == 1 && !eval.results[0].compiled)
        #expect(store.list().projects.count == 1)
    }

    @Test func evalProjectNamesAreUnique() {
        let first = EvalRunner.projectName(index: 0, prompt: "A counter app", existing: [])
        let second = EvalRunner.projectName(index: 0, prompt: "A counter app", existing: [first])
        #expect(first.hasPrefix("Eval 01 "))
        #expect(second != first && second.hasPrefix("Eval 01 "))
        #expect(first.count <= EvalRunner.maxNameLength && second.count <= EvalRunner.maxNameLength)
    }

    @Test func evalsGetTheSameDesignReferenceAsTheApp() async throws {
        struct Guide: DesignGuideProviding { func text(for slug: String) -> String? { "Be native." } }
        struct Fetcher: DocsFetching { func fetch(_ url: URL) async throws -> (status: Int, data: Data) { (404, Data()) } }
        final class Cache: DocsCaching, @unchecked Sendable {
            func get(_ path: String) -> DocsPage? { nil }
            func put(_ path: String, _ page: DocsPage) {}
        }
        let read = ContentBlock.toolUse(id: "g", name: "design_guide", input: try? JSONValue.parse(#"{"topic":"overview"}"#),
                                        rawInput: #"{"topic":"overview"}"#)
        let usage = TokenUsage(input: 1, output: 1)
        let backend = ScriptedBackend([
            .turn(AgentTurn(content: [read], stopReason: .toolUse, usage: usage, servedModel: "claude-haiku-5-5")),
            .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: usage, servedModel: "claude-haiku-5-5")),
            .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: usage, servedModel: "claude-haiku-5-5")),
        ])
        let eval = EvalRunner(prompts: ["a"], store: makeStore(), model: .haiku, makeBackend: { _ in backend },
                              builder: OKBuilder(), isKnownSymbol: { _ in true },
                              reference: AgentReference(guide: Guide(), docs: AppleDocsLookup(fetcher: Fetcher(), cache: Cache())),
                              onRunFinished: { _, _, _ in nil })
        await eval.run()
        let result = backend.requests[1].messages.last?.content.first
        guard case .toolResult(_, let text, let isError, _, _)? = result else { Issue.record("no tool result"); return }
        #expect(text == "Be native." && !isError)
    }
}

/// The host's run handler, scripted: hands out reports in order (then a plain healthy one) and records the requests.
@MainActor
private final class RunStub {
    var reports: [AgentAppRunReport]
    private(set) var requests: [AgentAppRunRequest] = []
    init(_ reports: [AgentAppRunReport]) { self.reports = reports }
    var handler: AgentRunHandler {
        { [self] request in
            requests.append(request)
            return reports.isEmpty ? AgentAppRunReport(outcome: .running, ranForMs: 5_000) : reports.removeFirst()
        }
    }
}

private func shotReport(_ outcome: AgentAppRunOutcome = .running, file: String = "run-a/app-run-1/shot.jpg") -> AgentAppRunReport {
    AgentAppRunReport(outcome: outcome, ranForMs: 5_000,
                      shot: CapturedShot(run: "app-run-1", file: file, bytes: 1, width: 1, height: 1, blank: false, tree: nil))
}

@MainActor @Suite struct EvalRunnerLaunchTests {
    private func makeEval(prompts: [String] = ["a", "b"], repetitions: Int = 1, budget: Double = 1_000,
                          stub: RunStub, extraTurns: Int = 0, prepared: [String] = [],
                          onPrepare: @escaping (Int) -> Void = { _ in }) -> EvalRunner {
        EvalRunner(prompts: prompts, store: makeStore(), model: .haiku, repetitions: repetitions,
                   budgetUSD: budget,
                   makeBackend: { _ in ScriptedBackend(steps(builds: 1) + Array(steps(builds: 0).prefix(extraTurns))) },
                   builder: OKBuilder(), isKnownSymbol: { _ in true },
                   makeRunApp: { _, _ in stub.handler },
                   prepareRun: { index, _ in onPrepare(index); return nil },
                   onRunFinished: { _, _, _ in nil })
    }

    @Test func theFinalCheckAsksForAScreenshot() async {
        let stub = RunStub([shotReport()])
        let eval = makeEval(prompts: ["a"], stub: stub)
        await eval.run()
        #expect(stub.requests.first.map { $0.isFinal && $0.screenshot } == true)
    }

    @Test func aCleanLaunchPassesAndKeepsTheRunCountAndShot() async {
        let eval = makeEval(prompts: ["a"], stub: RunStub([shotReport()]))
        await eval.run()
        let r = eval.results[0]
        #expect(r.passed && r.launch == .running && r.runCount == 1)
        #expect(r.screenshot == "run-a/app-run-1/shot.jpg")
    }

    @Test func aCrashedLaunchIsRecordedAndDoesNotPass() async {
        let crash = AgentAppRunReport(outcome: .crashed, ranForMs: 300,
                                      crash: GuestCrashSummary(kind: .signal, signal: 5, name: "SIGTRAP", reason: "nil", frames: []))
        let eval = makeEval(prompts: ["a"], stub: RunStub([crash, crash]), extraTurns: 2)
        await eval.run()
        let r = eval.results[0]
        #expect(r.launch == .crashed && !r.passed)
        #expect(eval.summary.crashCount == 1)
    }

    @Test func aMissingShotGetsOneEvalOnlyCaptureAndKeepsTheAgentsVerdict() async {
        let stub = RunStub([AgentAppRunReport(outcome: .running, ranForMs: 5_000), shotReport(file: "run-a/app-run-2/shot.jpg")])
        let eval = makeEval(prompts: ["a"], stub: stub)
        await eval.run()
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].screenshot && !stub.requests[1].isFinal)
        #expect(eval.results[0].screenshot == "run-a/app-run-2/shot.jpg")
        #expect(eval.results[0].launch == .running && eval.results[0].runCount == 1)
    }

    @Test func aBlankShotCountsAsMissing() async {
        var blank = shotReport()
        blank.shot?.blank = true
        blank.shot?.file = ""
        let eval = makeEval(prompts: ["a"], stub: RunStub([blank, blank]))
        await eval.run()
        #expect(eval.results[0].screenshot == nil)
    }

    @Test func aBuildThatFailsGetsNoCaptureRun() async {
        let stub = RunStub([])
        let eval = EvalRunner(prompts: ["a"], store: makeStore(), model: .haiku,
                              makeBackend: { _ in ScriptedBackend(steps(builds: 4, endTurn: false)) }, builder: FailingBuilder(),
                              isKnownSymbol: { _ in true }, makeRunApp: { _, _ in stub.handler },
                              onRunFinished: { _, _, _ in nil })
        await eval.run()
        #expect(stub.requests.isEmpty && !eval.results[0].compiled && eval.results[0].launch == .unavailable)
    }

    @Test func repetitionsRunEveryPromptBeforeRepeatingAny() async {
        var order: [Int] = []
        let eval = makeEval(prompts: ["a", "b"], repetitions: 2, stub: RunStub([]), onPrepare: { order.append($0) })
        await eval.run()
        #expect(order == [0, 1, 0, 1])
        #expect(eval.results.map(\.promptIndex) == [0, 1, 0, 1] && eval.results.map(\.repetition) == [0, 0, 1, 1])
        #expect(eval.state == .finished(.completed))
    }

    @Test func repetitionsAreClampedToOneThroughThree() {
        #expect(makeEval(repetitions: 0, stub: RunStub([])).repetitions == 1)
        #expect(makeEval(repetitions: 9, stub: RunStub([])).repetitions == 3)
    }

    @Test func reachingTheBudgetSkipsTheRestAndStopsByBudget() async {
        let eval = makeEval(prompts: ["a", "b"], repetitions: 2, budget: 0.0001, stub: RunStub([]))
        await eval.run()
        #expect(eval.state == .finished(.stoppedByBudget))
        #expect(eval.results.count == 4)
        #expect(eval.results[0].costUSD ?? 0 >= 0.0001 && !eval.results[0].skipped)
        #expect(eval.results.dropFirst().allSatisfy { $0.skipped })
        #expect(eval.results.map(\.promptIndex) == [0, 1, 0, 1] && eval.results.map(\.repetition) == [0, 0, 1, 1])
        #expect(eval.summary.count == 1 && eval.summary.skippedCount == 3)
    }

    @Test func spendingUnderTheBudgetNeverStopsTheEval() async {
        let eval = makeEval(repetitions: 2, budget: 1_000, stub: RunStub([]))
        await eval.run()
        #expect(eval.state == .finished(.completed) && eval.results.count == 4 && eval.spentUSD < 1_000)
    }

    @Test func aRunWithOneUnpricedTurnStillCountsItsPricedTurnsTowardTheBudget() async {
        let build = ContentBlock.toolUse(id: "b", name: "build", input: try? JSONValue.parse("{}"), rawInput: "{}")
        let usage = TokenUsage(input: 1_000, output: 100)
        let script: [ScriptedBackend.Step] = [
            .turn(AgentTurn(content: [build], stopReason: .toolUse, usage: usage, servedModel: "claude-haiku-5-5")),
            .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: usage, servedModel: "claude-mystery-9")),
        ]
        let pricedTurn = Pricing.cost(usage, prices: AgentModel.haiku.prices) ?? 0
        let eval = EvalRunner(prompts: ["a", "b"], store: makeStore(), model: .haiku, budgetUSD: pricedTurn / 2,
                              makeBackend: { _ in ScriptedBackend(script) }, builder: OKBuilder(),
                              isKnownSymbol: { _ in true }, makeRunApp: { _, _ in RunStub([]).handler },
                              onRunFinished: { _, _, _ in nil })
        await eval.run()
        #expect(eval.results[0].costUSD == nil)
        #expect(eval.spentUSD == pricedTurn && pricedTurn > 0)
        #expect(eval.state == .finished(.stoppedByBudget) && eval.results[1].skipped)
    }

    @Test func anOpenAIModelIsPricedAtItsOwnRatesAndStopsAtTheBudget() async throws {
        let gpt = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")
        let usage = TokenUsage(input: 2_000, output: 300, cacheRead: 1_000)
        let script: [ScriptedBackend.Step] = [
            .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: usage, servedModel: "gpt-5.5-2026-04-23")),
        ]
        let perRun = try #require(Pricing.cost(usage, prices: gpt.prices))
        let eval = EvalRunner(prompts: ["a", "b"], store: makeStore(), model: gpt, budgetUSD: perRun / 2,
                              makeBackend: { _ in ScriptedBackend(script) }, builder: OKBuilder(),
                              isKnownSymbol: { _ in true }, makeRunApp: { _, _ in RunStub([]).handler },
                              onRunFinished: { _, _, _ in nil })
        await eval.run()
        #expect(eval.spentUSD == perRun)
        #expect(eval.state == .finished(.stoppedByBudget) && eval.results[1].skipped)
    }

    @Test func anUnpricedModelCantStartAnEval() {
        let local = CustomEndpointConfig(name: "Mac", baseURL: URL(string: "http://localhost:11434/v1")!, format: .openAIChat,
                                         modelID: "llama3").model
        #expect(EvalRunner.cantRunReason(local) == ModelPickerModel.unpricedReason)
        #expect(EvalRunner.cantRunReason(ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")) == nil)
        #expect(EvalRunner.cantRunReason(nil) != nil)
    }

    @Test func everyModelTheEvalOffersHasAPrice() {
        #expect([AgentModel.opus, .sonnet, .haiku].allSatisfy { Pricing.cost(TokenUsage(input: 1, output: 1), prices: $0.prices) != nil })
    }
}

/// Succeeds for the first project it sees, fails for every other.
private final class SwitchingBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var first: UUID?
    func build(projectID: UUID) async -> AgentBuildResult {
        let isFirst = lock.withLock { () -> Bool in
            if first == nil { first = projectID }
            return first == projectID
        }
        return isFirst ? .succeeded : await FailingBuilder().build(projectID: projectID)
    }
}

@Suite struct EvalPresentationTests {
    @Test func theCostRangeIsThePerAppAssumptionTimesTheAppCount() throws {
        let range = try #require(EvalCostEstimate.range(model: .opus, apps: 10))
        let low = try #require(Pricing.cost(EvalCostEstimate.lowPerApp, prices: AgentModel.opus.prices))
        let high = try #require(Pricing.cost(EvalCostEstimate.highPerApp, prices: AgentModel.opus.prices))
        #expect(abs(range.lowerBound - low * 10) < 1e-9)
        #expect(abs(range.upperBound - high * 10) < 1e-9)
        #expect(range.lowerBound < range.upperBound)
    }

    @Test func cheaperModelsEstimateLess() {
        #expect(EvalCostEstimate.range(model: .haiku, apps: 10)!.upperBound
            < EvalCostEstimate.range(model: .opus, apps: 10)!.lowerBound)
    }

    @Test func theEstimateUsesTheModelsOwnPrices() throws {
        let gpt = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")
        let range = try #require(EvalCostEstimate.range(model: gpt, apps: 4))
        #expect(abs(range.upperBound - (try #require(Pricing.cost(EvalCostEstimate.highPerApp, prices: gpt.prices))) * 4) < 1e-9)
    }

    @Test func anUnpricedModelHasNoEstimate() {
        #expect(EvalCostEstimate.range(model: ModelMetadataTable.resolve(provider: .anthropic, id: "claude-mystery-9"), apps: 10) == nil)
        #expect(EvalCostEstimate.text(model: ModelMetadataTable.resolve(provider: .anthropic, id: "claude-mystery-9"), apps: 10) == "unknown")
    }

    @Test func theAssumptionNamesItsTokenCounts() {
        #expect(EvalCostEstimate.assumption.contains("30k") && EvalCostEstimate.assumption.contains("200k"))
    }

    @Test(arguments: [(0.4, "0s"), (38.0, "38s"), (72.4, "1m 12s"), (3_725.0, "62m 5s")])
    func durationsAreShort(seconds: Double, expected: String) {
        #expect(AgentFormat.duration(seconds) == expected)
    }

    @Test func aResultLineListsAttemptsTurnsTokensCostAndTime() {
        let result = EvalResult(prompt: "p", compiled: true, buildAttempts: 1, turns: 4,
                                usage: TokenUsage(input: 12_000, output: 3_000), costUSD: 0.123, seconds: 38)
        let detail = EvalPresentation.detail(result)
        #expect(detail == "1 build\u{00A0}· 4 turns\u{00A0}· 12k in\u{00A0}· 3k out\u{00A0}· $0.12\u{00A0}· 38s")
        // A line can break after a "·" but never before it.
        #expect(!detail.contains(" ·"))
    }

    @Test func aRecordRoundTripsWithItsSummary() throws {
        let results = [EvalResult(prompt: "p", compiled: false, buildAttempts: 4, turns: 9,
                                  usage: TokenUsage(), costUSD: nil, seconds: 10, runFolder: "x-agent-P")]
        let record = EvalRecord(model: "claude-opus-5-5", status: .needsKey, promptCount: 10, results: results)
        let decoded = try EvalRecord.decode(record.encoded())
        #expect(decoded == record)
        #expect(decoded.summary == EvalSummary.make(results))
        #expect(decoded.schema == EvalRecord.currentSchema)
        #expect(decoded.results[0].runFolder == "x-agent-P")
    }
}
