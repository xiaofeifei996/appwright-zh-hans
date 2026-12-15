import Testing
import Foundation
@testable import EditRunKit

private func request(outcome: String = "succeeded", snapshotID: Int? = 3, review: AgentReview? = nil, index: Int = 0) -> AgentRequestSummary {
    AgentRequestSummary(index: index, prompt: "p", firstMessageIndex: 0, outcome: outcome, outcomeDetail: nil,
                        usage: TokenUsage(), costUSD: nil, filesChanged: ["A.swift"], log: [],
                        startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 1, snapshotID: snapshotID, review: review)
}
private let review = AgentReview(findings: [], usage: TokenUsage(), costUSD: nil, model: "m", reviewedAt: Date(timeIntervalSince1970: 0))

@Suite struct AgentReviewButtonStateTests {
    private func state(_ r: AgentRequestSummary, hasEnd: Bool = true, isLocked: Bool = false, reviewing: Int? = nil) -> AgentReviewButtonState {
        AgentReviewButtonState.state(request: r, hasEnd: hasEnd, isLocked: isLocked, reviewingIndex: reviewing)
    }

    @Test func aFinishedRequestThatChangedFilesOffersReview() {
        #expect(state(request()) == .review)
    }

    @Test func anAnswerNeverOffersReview() {
        #expect(state(request(outcome: "answered")) == .hidden)
    }

    @Test func aRequestWithNoSavedEndStateIsHidden() {
        #expect(state(request(), hasEnd: false) == .hidden)
        #expect(state(request(snapshotID: nil)) == .hidden)
    }

    @Test func stoppedAndFailedRequestsThatChangedFilesStillOfferReview() {
        for outcome in ["turn_limit", "cancelled", "api_error", "failed_builds", "ended_without_build"] {
            #expect(state(request(outcome: outcome)) == .review)
        }
    }

    @Test func aReviewedRequestOffersReviewAgain() {
        #expect(state(request(review: review)) == .reviewAgain)
    }

    @Test func nothingIsOfferedWhileAnythingRunsOrWaits() {
        #expect(state(request(), isLocked: true) == .hidden)
        #expect(state(request(review: review), isLocked: true) == .hidden)
    }

    @Test func theRequestUnderReviewShowsRunningAndTheOthersHide() {
        #expect(state(request(index: 2), isLocked: true, reviewing: 2) == .running)
        #expect(state(request(index: 1), isLocked: true, reviewing: 2) == .hidden)
    }
}

@Suite struct AgentReviewFixPromptTests {
    private let findings = [
        ReviewFinding(severity: .high, file: "A.swift", line: 42, problem: "Crashes on empty list.", fix: "Guard the index."),
        ReviewFinding(severity: .low, file: "B.swift", line: nil, problem: "Label is clipped.", fix: "Allow two lines."),
    ]

    @Test func listsEverySelectedFindingWithItsLocationProblemAndFix() throws {
        let prompt = try #require(AgentReviewFixPrompt.make(requestNumber: 3, findings: findings, selected: [0, 1]))
        #expect(prompt.contains("Request 3"))
        #expect(prompt.contains("1. [high] A.swift:42 — Crashes on empty list. Fix: Guard the index."))
        #expect(prompt.contains("2. [low] B.swift — Label is clipped. Fix: Allow two lines."))
    }

    @Test func aDeselectedFindingIsLeftOut() throws {
        let prompt = try #require(AgentReviewFixPrompt.make(requestNumber: 1, findings: findings, selected: [1]))
        #expect(!prompt.contains("A.swift") && prompt.contains("B.swift"))
        #expect(prompt.contains("1. [low]"))  // numbered afresh
    }

    @Test func nothingSelectedMakesNoPrompt() {
        #expect(AgentReviewFixPrompt.make(requestNumber: 1, findings: findings, selected: []) == nil)
        #expect(AgentReviewFixPrompt.make(requestNumber: 1, findings: [], selected: [0]) == nil)
    }
}
