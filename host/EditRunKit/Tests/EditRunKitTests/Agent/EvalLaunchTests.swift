import Testing
import Foundation
@testable import EditRunKit

@Suite struct EvalLaunchTests {
    private static let crash = GuestCrashSummary(kind: .signal, signal: 5, name: "SIGTRAP", reason: "nil", frames: [])

    private func classify(_ report: AgentAppRunReport?) -> EvalLaunch {
        EvalLaunch.classify(report, hangThresholdMs: EvalLaunch.hangThresholdMs)
    }

    @Test func aHealthyRunIsRunning() {
        #expect(classify(AgentAppRunReport(outcome: .running, ranForMs: 5_000)) == .running)
    }

    @Test func aCrashAndALaunchFailureAreTheirOwnOutcomes() {
        #expect(classify(AgentAppRunReport(outcome: .crashed, crash: Self.crash)) == .crashed)
        #expect(classify(AgentAppRunReport(outcome: .launchFailed, detail: "no runtime")) == .launchFailed)
    }

    @Test func aRunningAppWithALongMainThreadHangIsHung() {
        let hang = GuestDiagnostics(hangs: [GuestHang(ms: 800), GuestHang(ms: EvalLaunch.hangThresholdMs)])
        #expect(classify(AgentAppRunReport(outcome: .running, diagnostics: hang)) == .hung)
    }

    @Test func aShortHangStillCountsAsRunning() {
        let hang = GuestDiagnostics(hangs: [GuestHang(ms: EvalLaunch.hangThresholdMs - 1)])
        #expect(classify(AgentAppRunReport(outcome: .running, diagnostics: hang)) == .running)
    }

    @Test func noReportUnavailableAndUserStopAreUnavailable() {
        #expect(classify(nil) == .unavailable)
        #expect(classify(AgentAppRunReport(outcome: .unavailable, detail: "no certificate")) == .unavailable)
        #expect(classify(AgentAppRunReport(outcome: .stoppedByUser)) == .unavailable)
    }

    @Test func aRunPassesOnlyWhenItCompiledAndLaunchedCleanly() {
        func result(compiled: Bool, launch: EvalLaunch) -> EvalResult {
            EvalResult(prompt: "p", compiled: compiled, buildAttempts: 1, turns: 1, usage: TokenUsage(), costUSD: 0,
                       seconds: 1, launch: launch)
        }
        #expect(result(compiled: true, launch: .running).passed)
        #expect(!result(compiled: true, launch: .crashed).passed)
        #expect(!result(compiled: true, launch: .hung).passed)
        #expect(!result(compiled: true, launch: .unavailable).passed)
        #expect(!result(compiled: false, launch: .running).passed)
    }

    @Test func aPassingLaunchReadsAsLaunchedNotAsInProgress() {
        #expect(EvalLaunch.running.label == "Launched")
    }

    @Test func aSkippedRunNeverPasses() {
        let skipped = EvalResult.skipped(promptIndex: 3, repetition: 1, prompt: "p")
        #expect(skipped.skipped && !skipped.passed && skipped.promptIndex == 3 && skipped.repetition == 1)
    }
}
