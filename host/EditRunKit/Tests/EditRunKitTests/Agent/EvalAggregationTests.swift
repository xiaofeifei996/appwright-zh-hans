import Testing
import Foundation
@testable import EditRunKit

private func result(_ prompt: Int, _ rep: Int, compiled: Bool = true, launch: EvalLaunch = .running,
                    cost: Double? = 1, seconds: Double = 10, attempts: Int = 1) -> EvalResult {
    EvalResult(promptIndex: prompt, repetition: rep, prompt: "Prompt \(prompt)", compiled: compiled,
               buildAttempts: attempts, turns: 2, usage: TokenUsage(), costUSD: cost, seconds: seconds, launch: launch)
}

@Suite struct EvalAggregationTests {
    /// 2 prompts × 3 reps: prompt 0 passes twice and crashes once, prompt 1 compiles once, fails to build once, and is skipped once.
    private let mixed: [EvalResult] = [
        result(0, 0), result(0, 1, launch: .crashed), result(0, 2),
        result(1, 0, launch: .hung), result(1, 1, compiled: false, launch: .unavailable, cost: 3, attempts: 4),
        .skipped(promptIndex: 1, repetition: 2, prompt: "Prompt 1"),
    ]

    @Test func ratesAndCountsCoverOnlyTheRunsThatHappened() {
        let s = EvalSummary.make(mixed)
        #expect(s.count == 5 && s.skippedCount == 1)
        #expect(s.passCount == 2 && s.passRate == 2.0 / 5.0)
        #expect(s.compiledCount == 4 && s.compileRate == 4.0 / 5.0)
        #expect(s.crashCount == 1)
    }

    @Test func launchRateIsRunningAppsOverCompiledApps() {
        // 4 compiled; 2 launched and stayed healthy (the crash and the hang don't count).
        #expect(EvalSummary.make(mixed).launchRate == 2.0 / 4.0)
    }

    @Test func skippedRunsAreLeftOutOfMeans() {
        let s = EvalSummary.make(mixed)
        #expect(s.meanCostUSD == (1 + 1 + 1 + 1 + 3) / 5.0)
        #expect(s.meanBuildAttempts == (1 + 1 + 1 + 1 + 4) / 5.0)
        #expect(s.medianSeconds == 10)
    }

    @Test func eachPromptTalliesItsPassesOverItsRuns() {
        let tallies = EvalSummary.make(mixed).perPrompt
        #expect(tallies == [EvalSummary.PromptTally(promptIndex: 0, prompt: "Prompt 0", passed: 2, ran: 3),
                            EvalSummary.PromptTally(promptIndex: 1, prompt: "Prompt 1", passed: 0, ran: 2)])
    }

    @Test func aPromptWhoseRunsWereAllSkippedStillAppearsWithZeroRuns() {
        let s = EvalSummary.make([result(0, 0), .skipped(promptIndex: 1, repetition: 0, prompt: "Prompt 1")])
        #expect(s.perPrompt.map(\.ran) == [1, 0])
    }

    @Test func noResultsGiveZeroRates() {
        let s = EvalSummary.make([])
        #expect(s.passRate == 0 && s.launchRate == 0 && s.compileRate == 0 && s.perPrompt.isEmpty)
    }

    @Test func aTallyReadsAsAShortNameAndPassesOverRuns() {
        let tally = EvalSummary.PromptTally(promptIndex: 8, prompt: EvalPrompts.all[8], passed: 2, ran: 3)
        #expect(EvalPresentation.tally(tally).hasSuffix(" 2/3"))
        #expect(EvalPresentation.tally(tally).lowercased().contains("tic"))
    }

    @Test func aRecordRoundTripsRepetitionsBudgetAndSkippedRuns() throws {
        let record = EvalRecord(model: "claude-opus-5-5", status: .stoppedByBudget, promptCount: 2, repetitions: 3,
                                budgetUSD: 10, results: mixed)
        let decoded = try EvalRecord.decode(record.encoded())
        #expect(decoded == record)
        #expect(decoded.schema == 2 && decoded.repetitions == 3 && decoded.budgetUSD == 10)
        #expect(decoded.results.last?.skipped == true)
        #expect(EvalRecord.Status.stoppedByBudget.rawValue == "stopped_by_budget")
    }

    @Test func aRecordSavedBeforeProvidersStillLoads() throws {
        let record = EvalRecord(model: "claude-opus-5-5", status: .completed, promptCount: 1, results: [])
        var json = String(decoding: try record.encoded(), as: UTF8.self)
        json = json.replacingOccurrences(of: #""provider" : "anthropic",\n"#, with: "")
        #expect(!json.contains("provider"))
        let decoded = try EvalRecord.decode(Data(json.utf8))
        #expect(decoded.provider == nil)
        #expect(decoded.resolvedProvider == .anthropic)
    }

    @Test func theProviderRoundTrips() throws {
        let record = EvalRecord(model: "gpt-5.5", provider: .openai, status: .completed, promptCount: 1, results: [])
        let decoded = try EvalRecord.decode(record.encoded())
        #expect(decoded.provider == .openai)
        #expect(decoded.schema == 2)
    }

    @Test func theLaunchAndScreenshotSurviveARoundTrip() throws {
        var r = result(0, 0, launch: .hung)
        r = EvalResult(promptIndex: 0, repetition: 1, prompt: r.prompt, compiled: true, buildAttempts: 1, turns: 2,
                       usage: TokenUsage(), costUSD: 1, seconds: 1, runFolder: "f", launch: .hung, runCount: 3,
                       screenshot: "f/app-run-3/shot.jpg")
        let decoded = try JSONDecoder().decode(EvalResult.self, from: JSONEncoder().encode(r))
        #expect(decoded == r && decoded.launch == .hung && decoded.runCount == 3 && decoded.screenshot == "f/app-run-3/shot.jpg")
    }
}
