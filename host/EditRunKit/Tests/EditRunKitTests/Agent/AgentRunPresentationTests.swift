import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentRunHeaderTests {
    @Test func showsCountsAgainstTheirCaps() {
        let header = AgentRunHeader(turns: 3, failedBuilds: 1, caps: .init(), usage: TokenUsage(), costUSD: 0.142)
        #expect(header.turns == "3/40")
        #expect(header.failedBuilds == "1/4")
        #expect(header.cost == "$0.14")
    }

    @Test func showsTokensInOutAndCachedSeparately() {
        let header = AgentRunHeader(turns: 1, failedBuilds: 0, caps: .init(),
                                    usage: TokenUsage(input: 12_400, output: 3_100, cacheRead: 30_200, cacheWrite: 800),
                                    costUSD: nil)
        #expect(header.tokensIn == "12k")
        #expect(header.tokensOut == "3.1k")
        #expect(header.tokensCached == "31k")
    }

    @Test func anUnknownCostShowsADash() {
        #expect(AgentRunHeader(turns: 0, failedBuilds: 0, caps: .init(), usage: TokenUsage(), costUSD: nil).cost == "—")
    }

    @Test(arguments: [
        (AgentRunner.Phase.idle, "Starting"),
        (.thinking(turn: 2), "Thinking"),
        (.tool(name: "write_file"), "Writing files"),
        (.tool(name: "edit_file"), "Editing files"),
        (.tool(name: "read_file"), "Reading files"),
        (.building, "Building"),
    ])
    func statusNamesWhatTheAgentIsDoing(phase: AgentRunner.Phase, expected: String) {
        #expect(AgentRunHeader.status(phase) == expected)
    }

    @Test func aFinishedRunHasNoStatus() {
        #expect(AgentRunHeader.status(.finished(.cancelled)) == nil)
    }
}

@Suite struct AgentOutcomeSummaryTests {
    private let caps = AgentRunner.Caps()

    @Test func successIsTheOnlySuccessToneAndLaunches() {
        let summary = AgentOutcomeSummary(.succeeded(launched: true), caps: caps)
        #expect(summary.tone == .success)
        #expect(summary.launches)
        #expect(summary.action == nil)
    }

    @Test func failedBuildsListErrorsBeforeWarnings() {
        let warning = Diagnostic(file: "A.swift", line: 1, column: 1, severity: .warning, message: "w")
        let error = Diagnostic(file: "B.swift", line: 2, column: 3, severity: .error, message: "e")
        let summary = AgentOutcomeSummary(.failedBuilds([warning, error]), caps: caps)
        #expect(summary.tone == .failure)
        #expect(summary.diagnostics == [error, warning])
        #expect(summary.message.contains("4"))
        #expect(!summary.launches)
    }

    @Test func needsKeyLinksToSettings() {
        let summary = AgentOutcomeSummary(.needsKey, caps: caps)
        #expect(summary.action == .openSettings)
    }

    /// A key that was never saved and a key the provider refused are different problems with different fixes.
    @Test func aMissingKeyAndARejectedKeyReadDifferently() {
        let missing = AgentOutcomeSummary(.missingKey, caps: caps)
        let rejected = AgentOutcomeSummary(.needsKey, caps: caps)
        #expect(missing.message == "Add an API key to use the agent.")
        #expect(missing.action == .addKey)
        #expect(rejected.message.hasPrefix("The provider didn't accept the saved key"))
        #expect(rejected.action == .openSettings)
    }

    @MainActor @Test func aMissingKeyErrorIsNotReportedAsARejectedOne() {
        #expect(AgentRunner.outcome(for: AgentError.missingKey, continuing: false) == .missingKey)
        #expect(AgentRunner.outcome(for: AgentError.unauthorized, continuing: false) == .needsKey)
    }

    /// The agent can run on any provider, so the cards never name Anthropic.
    @Test func providerMessagesDoNotNameAProvider() {
        for outcome in [AgentRunner.Outcome.needsKey, .missingKey, .apiError("x"), .newChatNeeded(detail: nil), .refused(category: nil)] {
            let message = AgentOutcomeSummary(outcome, caps: caps).message
            #expect(!message.contains("Anthropic") && !message.contains("Claude"), "\(outcome): \(message)")
        }
    }

    @Test func refusalShowsItsCategory() {
        #expect(AgentOutcomeSummary(.refused(category: "cyber"), caps: caps).detail == "cyber")
        #expect(AgentOutcomeSummary(.refused(category: nil), caps: caps).detail == nil)
    }

    @Test func apiErrorsShowTheTextVerbatim() {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"bad"}}"#
        let summary = AgentOutcomeSummary(.apiError(body), caps: caps)
        #expect(summary.detail == body)
        #expect(summary.tone == .failure)
    }

    @Test func buildUnavailableShowsTheReasonVerbatim() {
        #expect(AgentOutcomeSummary(.buildUnavailable("Restart the app."), caps: caps).detail == "Restart the app.")
    }

    @Test func turnLimitNamesTheCap() {
        #expect(AgentOutcomeSummary(.turnLimit, caps: caps).message.contains("40"))
    }
}

@Suite struct AgentStreamTextTests {
    @Test func textDeltasAccumulateWithinATurn() {
        let s = AgentStreamText().applying(.text("Hello"), turn: 1).applying(.text(" world"), turn: 1)
        #expect(s.text == "Hello world")
    }

    @Test func resetDropsThePartialText() {
        let s = AgentStreamText().applying(.text("Partial"), turn: 1).applying(.reset, turn: 1)
        #expect(s.text.isEmpty)
        #expect(!s.isThinking)
    }

    @Test func aNewTurnStartsFresh() {
        let s = AgentStreamText().applying(.text("Old"), turn: 1).applying(.text("New"), turn: 2)
        #expect(s.text == "New")
    }

    @Test func thinkingIsFlaggedButItsTextIsNotKept() {
        let s = AgentStreamText().applying(.thinking("secret plan"), turn: 1)
        #expect(s.isThinking)
        #expect(s.text.isEmpty)
        #expect(!s.applying(.text("Now"), turn: 1).isThinking)
    }

    @Test func keepsOnlyTheTail() {
        let long = String(repeating: "a", count: AgentStreamText.maxCharacters + 50) + "END"
        let s = AgentStreamText().applying(.text(long), turn: 1)
        #expect(s.text.count == AgentStreamText.maxCharacters)
        #expect(s.text.hasSuffix("END"))
    }
}

@Suite struct AgentRunFilesTests {
    @Test func aUniqueSuffixKeepsTwoRequestsInTheSameSecondApart() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = AgentRunFiles.folderName(startedAt: date, projectName: "Tip Calculator!", unique: "a1b2c3")
        let b = AgentRunFiles.folderName(startedAt: date, projectName: "Tip Calculator!", unique: "d4e5f6")
        #expect(a != b)
        #expect(a.hasSuffix("-agent-TipCalculator-a1b2c3"))
        #expect(a.contains("-agent-"))
    }

    @Test func folderNameHasTheTimestampAndModule() {
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        let name = AgentRunFiles.folderName(startedAt: date, projectName: "Tip Calculator!")
        #expect(name.hasSuffix("-agent-TipCalculator"))
        #expect(!name.contains(":"))
        #expect(name.hasPrefix("2026-"))
    }

    @Test func aProgressLineIsOneJSONLineEndingInANewline() throws {
        let line = AgentProgressLine(turn: 2, phase: "building", usage: TokenUsage(input: 5, output: 6),
                                     costUSD: 0.01, builds: 1, failedBuilds: 1, wallTimeSeconds: 3.5,
                                     events: ["tool error: line one\nline two"])
        let data = try line.jsonLine()
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.hasSuffix("\n"))
        #expect(text.dropLast().contains("\n") == false)
        let decoded = try JSONDecoder().decode(AgentProgressLine.self, from: data)
        #expect(decoded == line)
    }

    @Test func eventsDescribeEachLogEntry() {
        #expect(AgentProgressLine.event(.fileWritten(name: "A.swift", bytes: 12)) == "wrote A.swift (12 bytes)")
        #expect(AgentProgressLine.event(.build(succeeded: false, errorCount: 2)) == "build failed (2 errors)")
        #expect(AgentProgressLine.event(.build(succeeded: true, errorCount: 0)) == "build succeeded")
    }
}
