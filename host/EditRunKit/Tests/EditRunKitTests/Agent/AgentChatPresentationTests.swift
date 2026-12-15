import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentChatHeaderTests {
    @Test func namesAKnownModelAndTheContextSize() {
        #expect(AgentChatPresentation.headerSubtitle(model: "claude-opus-5-5", contextTokens: 12_400)
                == "Opus 5.5 · 12k tokens")
    }

    @Test func aModelThisBuildDoesntKnowShowsItsID() {
        #expect(AgentChatPresentation.headerSubtitle(model: "claude-future-9", contextTokens: 900)
                == "claude-future-9 · 900 tokens")
    }

    @Test func aChatOnAnotherProviderNamesTheProviderToo() {
        #expect(AgentChatPresentation.headerSubtitle(model: "llama3", provider: .custom, contextTokens: 2_000)
                == "Custom · llama3 · 2k tokens")
    }

    @Test func aThreadWithNoContextYetShowsOnlyTheModel() {
        #expect(AgentChatPresentation.headerSubtitle(model: "claude-haiku-5-5", contextTokens: 0) == "Haiku 5.5")
    }
}

@Suite struct AgentRequestOutcomeTests {
    /// History rows read the label saved in `thread.json`; they must say what the live outcome said.
    @Test(arguments: [
        ("succeeded", AgentRunner.Outcome.succeeded(launched: true)),
        ("failed_builds", .failedBuilds([])),
        ("turn_limit", .turnLimit),
        ("refused", .refused(category: nil)),
        ("needs_key", .needsKey),
        ("missing_key", .missingKey),
        ("api_error", .apiError("")),
        ("build_unavailable", .buildUnavailable("")),
        ("cancelled", .cancelled),
        ("ended_without_build", .endedWithoutBuild),
        ("new_chat_needed", .newChatNeeded(detail: nil)),
        ("context_full", .contextFull),
    ])
    func aSavedLabelReadsLikeTheLiveOutcome(label: String, outcome: AgentRunner.Outcome) {
        let live = AgentOutcomeSummary(outcome, caps: .init())
        let saved = AgentRequestOutcome(label: label, detail: nil)
        #expect(saved.title == live.title)
        #expect(saved.symbol == live.symbol)
        #expect(saved.tone == live.tone)
    }

    @Test func keepsTheSavedDetail() {
        let saved = AgentRequestOutcome(label: "failed_builds", detail: "ContentView.swift:3:5: error: mismatch")
        #expect(saved.detail == "ContentView.swift:3:5: error: mismatch")
    }

    @Test(arguments: ["incomplete", "something_new"])
    func anUnfinishedOrUnknownLabelIsNeutral(label: String) {
        let saved = AgentRequestOutcome(label: label, detail: nil)
        #expect(saved.title == "Didn't Finish")
        #expect(saved.tone == .neutral)
    }
}

@Suite struct AgentRequestDigestTests {
    private func usage(_ turn: Int) -> AgentLogEntry.Kind {
        .turnUsage(turn: turn, usage: TokenUsage(input: 10, output: 5), costUSD: 0.01)
    }

    @Test func countsTurnsAndBuildsWithTimeAndCost() {
        let log: [AgentLogEntry.Kind] = [
            .toolCall(name: "write_file", target: "A.swift"), .fileWritten(name: "A.swift", bytes: 10), usage(1),
            .build(succeeded: false, errorCount: 2), usage(2),
            .build(succeeded: true, errorCount: 0), usage(3),
        ]
        let digest = AgentRequestDigest(log: log.enumerated().map { AgentLogEntry(id: $0, kind: $1) },
                                        wallTimeSeconds: 72, costUSD: 0.0412, filesChanged: [])
        #expect(digest.stats == "3 turns · 2 builds · 1m 12s · $0.04")
    }

    @Test func singularCountsAndAnUnknownCostIsLeftOut() {
        let digest = AgentRequestDigest(log: [AgentLogEntry(id: 0, kind: usage(1))], wallTimeSeconds: 8,
                                        costUSD: nil, filesChanged: [])
        #expect(digest.stats == "1 turn · 0 builds · 8s")
    }

    @Test func namesUpToTwoChangedFilesThenCountsTheRest() {
        func files(_ names: [String]) -> String? {
            AgentRequestDigest(log: [], wallTimeSeconds: 0, costUSD: nil, filesChanged: names).filesChanged
        }
        #expect(files([]) == nil)
        #expect(files(["A.swift"]) == "A.swift")
        #expect(files(["A.swift", "B.swift"]) == "A.swift, B.swift")
        #expect(files(["A.swift", "B.swift", "C.swift", "D.swift"]) == "A.swift, B.swift and 2 more")
    }

    @Test func readsASavedSummary() {
        let summary = AgentRequestSummary(
            index: 0, prompt: "p", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
            usage: TokenUsage(), costUSD: 0.2, filesChanged: ["A.swift"],
            log: [AgentLogEntry(id: 0, kind: usage(1)), AgentLogEntry(id: 1, kind: .build(succeeded: true, errorCount: 0))],
            startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 30)
        let digest = AgentRequestDigest(summary)
        #expect(digest.stats == "1 turn · 1 build · 30s · $0.20")
        #expect(digest.filesChanged == "A.swift")
    }
}
