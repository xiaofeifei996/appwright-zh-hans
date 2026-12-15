import Foundation

/// Pass/fail for `-agent-chat-review-e2e`: one request changes a file, it is reviewed (scripted reviewer, two findings),
/// one finding is deselected, and Fix these sends the other as a new request. Checks what a user would notice: the
/// reviewer saw the intent and the diff but none of the chat, could only read, left the files alone, its result survived
/// a reload and Fix these asked for exactly the findings left selected.
public enum AgentChatReviewE2EVerdict {
    public struct Observation: Sendable {
        public var requestOutcomes: [String]
        public var buttonBeforeReview: String
        public var buttonAfterReview: String
        public var findingsReturned: Int
        /// Findings read back from the thread file after the review.
        public var findingsReloaded: Int
        public var reviewerMessageCount: Int
        public var reviewerFirstMessage: String
        public var reviewerToolNames: [String]
        /// Phrases from the chat (earlier prompts and replies) found in what the reviewer was sent.
        public var leakedPhrases: [String]
        public var filesBeforeReview: [String: String]
        public var filesAfterReview: [String: String]
        /// The prompt of the request Fix these started, as saved.
        public var fixPrompt: String?
        public var keptProblem: String
        public var droppedProblem: String
        /// What the user asked in the reviewed request.
        public var intent: String
        public var sessionLastError: String?

        public init(requestOutcomes: [String], buttonBeforeReview: String, buttonAfterReview: String, findingsReturned: Int,
                    findingsReloaded: Int, reviewerMessageCount: Int, reviewerFirstMessage: String,
                    reviewerToolNames: [String], leakedPhrases: [String], filesBeforeReview: [String: String],
                    filesAfterReview: [String: String], fixPrompt: String?, keptProblem: String, droppedProblem: String,
                    intent: String, sessionLastError: String?) {
            self.requestOutcomes = requestOutcomes; self.buttonBeforeReview = buttonBeforeReview
            self.buttonAfterReview = buttonAfterReview; self.findingsReturned = findingsReturned
            self.findingsReloaded = findingsReloaded; self.reviewerMessageCount = reviewerMessageCount
            self.reviewerFirstMessage = reviewerFirstMessage; self.reviewerToolNames = reviewerToolNames
            self.leakedPhrases = leakedPhrases; self.filesBeforeReview = filesBeforeReview
            self.filesAfterReview = filesAfterReview; self.fixPrompt = fixPrompt; self.keptProblem = keptProblem
            self.droppedProblem = droppedProblem; self.intent = intent; self.sessionLastError = sessionLastError
        }
    }

    public static func evaluate(_ o: Observation) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        func check(_ ok: Bool, _ reason: String) { if !ok { reasons.append(reason) } }

        check(o.buttonBeforeReview == "review", "the card showed \"\(o.buttonBeforeReview)\" before the review, not Review")
        check(o.buttonAfterReview == "reviewAgain", "the card showed \"\(o.buttonAfterReview)\" after the review, not Review again")
        check(o.findingsReturned > 0, "the review returned no findings")
        check(o.findingsReloaded == o.findingsReturned, "the saved thread held \(o.findingsReloaded) findings, not \(o.findingsReturned)")
        check(o.reviewerMessageCount == 1, "the reviewer's first request had \(o.reviewerMessageCount) messages, not 1")
        check(o.reviewerFirstMessage.contains(o.intent), "the reviewer wasn't told what the user asked")
        check(o.reviewerFirstMessage.contains("\n+") && o.reviewerFirstMessage.contains("\n-"), "the reviewer wasn't sent a diff")
        check(o.leakedPhrases.isEmpty, "chat history reached the reviewer: \(o.leakedPhrases)")
        let writers = Set(o.reviewerToolNames).subtracting(["list_files", "read_file", "grep_files", "report_findings"])
        check(writers.isEmpty, "the reviewer was offered tools beyond reading: \(writers.sorted())")
        check(o.filesAfterReview == o.filesBeforeReview, "the review changed project files")
        if let fix = o.fixPrompt {
            check(fix.contains(o.keptProblem), "Fix these left out the selected finding")
            check(!fix.contains(o.droppedProblem), "Fix these included the deselected finding")
        } else {
            reasons.append("Fix these started no request")
        }
        check(o.requestOutcomes.count == 3, "there were \(o.requestOutcomes.count) requests after Fix these, not 3 (question, change, fix)")
        check(o.sessionLastError == nil, "session error: \(o.sessionLastError ?? "")")
        return (reasons.isEmpty, reasons)
    }
}
