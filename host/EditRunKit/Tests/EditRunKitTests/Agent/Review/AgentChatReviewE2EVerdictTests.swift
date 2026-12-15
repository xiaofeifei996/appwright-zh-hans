import Testing
@testable import EditRunKit

@Suite struct AgentChatReviewE2EVerdictTests {
    private func good() -> AgentChatReviewE2EVerdict.Observation {
        .init(requestOutcomes: ["answered", "succeeded", "succeeded"], buttonBeforeReview: "review", buttonAfterReview: "reviewAgain",
              findingsReturned: 2, findingsReloaded: 2,
              reviewerMessageCount: 1, reviewerFirstMessage: "ask INTENT\n-old\n+new", reviewerToolNames: ["list_files", "read_file", "grep_files", "report_findings"],
              leakedPhrases: [], filesBeforeReview: ["A": "1"], filesAfterReview: ["A": "1"],
              fixPrompt: "Fix these: 1. [high] A.swift:1 — KEPT-PROBLEM", keptProblem: "KEPT-PROBLEM", droppedProblem: "DROPPED-PROBLEM",
              intent: "INTENT", sessionLastError: nil)
    }

    private func reasons(_ change: (inout AgentChatReviewE2EVerdict.Observation) -> Void) -> [String] {
        var o = good(); change(&o)
        return AgentChatReviewE2EVerdict.evaluate(o).reasons
    }

    @Test func aCleanRunPasses() {
        let verdict = AgentChatReviewE2EVerdict.evaluate(good())
        #expect(verdict.pass && verdict.reasons.isEmpty)
    }

    @Test func theReviewerMustStartFromOneMessageWithTheIntentAndNoChatHistory() {
        #expect(!reasons { $0.reviewerMessageCount = 3 }.isEmpty)
        #expect(!reasons { $0.reviewerFirstMessage = "no diff here" }.isEmpty)
        #expect(!reasons { $0.leakedPhrases = ["UNIQUE-REPLY"] }.isEmpty)
    }

    @Test func theReviewerMustHaveOnlyReadOnlyTools() {
        #expect(!reasons { $0.reviewerToolNames = ["read_file", "write_file", "report_findings"] }.isEmpty)
    }

    @Test func aReviewMustNotChangeProjectFiles() {
        #expect(!reasons { $0.filesAfterReview = ["A": "2"] }.isEmpty)
    }

    @Test func theReviewMustBeSavedAndShownAsReviewAgain() {
        #expect(!reasons { $0.findingsReloaded = 0 }.isEmpty)
        #expect(!reasons { $0.buttonAfterReview = "review" }.isEmpty)
        #expect(!reasons { $0.buttonBeforeReview = "hidden" }.isEmpty)
    }

    @Test func fixTheseMustSendOnlyTheSelectedFindingAsANewRequest() {
        #expect(!reasons { $0.fixPrompt = nil }.isEmpty)
        #expect(!reasons { $0.fixPrompt = "KEPT-PROBLEM DROPPED-PROBLEM" }.isEmpty)
        #expect(!reasons { $0.fixPrompt = "nothing" }.isEmpty)
        #expect(!reasons { $0.requestOutcomes = ["answered", "succeeded"] }.isEmpty)
    }

    @Test func aSessionErrorFails() {
        #expect(!reasons { $0.sessionLastError = "boom" }.isEmpty)
    }
}
