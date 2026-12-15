import Foundation
import AgentActivityModel

/// Pass/fail for `-agent-chat-e2e-background`: one request that is sent while the app is in the foreground, then runs
/// through a question and a ready-to-test pause while the app is (simulated) in the background. Everything the user
/// would see outside the app is checked: the Live Activity's phases and end state, the three notifications, and the
/// continued-processing tasks that carried the request.
extension AgentChatE2EVerdict {
    public struct TaskCompletion: Equatable, Sendable {
        public let id: String
        public let success: Bool
        public init(id: String, success: Bool) { self.id = id; self.success = success }
    }

    public struct BackgroundObservation: Sendable {
        /// Every phase the Live Activity showed, in order, consecutive repeats included.
        public var activityPhases: [AgentActivityState.Phase]
        /// The phase of the final state the activity ended with; nil if it never ended.
        public var activityEndedWith: AgentActivityState.Phase?
        public var notificationBodies: [String]
        /// Identifiers submitted to the system, in order.
        public var submissions: [String]
        public var completions: [TaskCompletion]
        /// The outcome label of each request.
        public var requestOutcomes: [String]
        /// The turn number of each model-turn entry in the request's summary, in order.
        public var turnNumbersInSummary: [Int]
        /// What the scripted final turn says; the done notification carries its first line.
        public var expectedDoneSummary: String

        public init(activityPhases: [AgentActivityState.Phase], activityEndedWith: AgentActivityState.Phase?,
                    notificationBodies: [String], submissions: [String], completions: [TaskCompletion],
                    requestOutcomes: [String], turnNumbersInSummary: [Int], expectedDoneSummary: String) {
            self.activityPhases = activityPhases; self.activityEndedWith = activityEndedWith
            self.notificationBodies = notificationBodies; self.submissions = submissions
            self.completions = completions; self.requestOutcomes = requestOutcomes
            self.turnNumbersInSummary = turnNumbersInSummary; self.expectedDoneSummary = expectedDoneSummary
        }
    }

    /// The phase sequence once edit/build noise and consecutive repeats are dropped.
    public static let expectedBackgroundPhases: [AgentActivityState.Phase] =
        [.thinking, .asking, .thinking, .readyToTest, .thinking, .done]
    public static let expectedQuestionNotification = "1 question needs your answer"
    public static let expectedReadyNotification = "Ready for you to test"
    /// The first run, the task resubmitted after the question, and the one after the ready-to-test pause.
    public static let expectedBackgroundSubmissions = 3

    public static func evaluate(background o: BackgroundObservation) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        let phases = collapsed(o.activityPhases.filter { $0 != .editing && $0 != .building })
        if phases != expectedBackgroundPhases {
            reasons.append("the Live Activity's phase sequence was \(phases.map(\.rawValue)), expected \(expectedBackgroundPhases.map(\.rawValue))")
        }
        if o.activityEndedWith != .done {
            reasons.append("the Live Activity ended \(o.activityEndedWith?.rawValue ?? "never"), expected done")
        }
        if !buildsBetweenSecondThinkingAndReady(o.activityPhases) {
            reasons.append("no building phase showed between the second thinking and ready to test: \(o.activityPhases.map(\.rawValue))")
        }
        reasons += notificationDifferences(o)
        reasons += taskDifferences(o)
        if o.requestOutcomes.count != 1 {
            reasons.append("\(o.requestOutcomes.count) requests ran, expected 1")
        }
        for outcome in o.requestOutcomes where outcome != "succeeded" {
            reasons.append("the request ended \(outcome), expected succeeded")
        }
        if o.turnNumbersInSummary.isEmpty || o.turnNumbersInSummary != Array(1...o.turnNumbersInSummary.count) {
            reasons.append("the summary's turn numbers were \(o.turnNumbersInSummary), expected 1…n with no gaps or restarts across the pauses")
        }
        return (reasons.isEmpty, reasons)
    }

    /// The second turn writes and builds before the run waits, so `.building` shows after the question was answered.
    private static func buildsBetweenSecondThinkingAndReady(_ phases: [AgentActivityState.Phase]) -> Bool {
        guard let asking = phases.firstIndex(of: .asking),
              let second = phases[(asking + 1)...].firstIndex(of: .thinking),
              let ready = phases[second...].firstIndex(of: .readyToTest) else { return false }
        return phases[second..<ready].contains(.building)
    }

    private static func collapsed<T: Equatable>(_ items: [T]) -> [T] {
        items.enumerated().filter { $0.offset == 0 || items[$0.offset - 1] != $0.element }.map(\.element)
    }

    private static func notificationDifferences(_ o: BackgroundObservation) -> [String] {
        let bodies = o.notificationBodies
        guard bodies.count == 3 else { return ["\(bodies.count) notifications posted, expected 3 (question, ready, done): \(bodies)"] }
        var reasons: [String] = []
        if bodies[0] != expectedQuestionNotification {
            reasons.append("notification 1 said \"\(bodies[0])\", expected \"\(expectedQuestionNotification)\"")
        }
        if bodies[1] != expectedReadyNotification {
            reasons.append("notification 2 said \"\(bodies[1])\", expected \"\(expectedReadyNotification)\"")
        }
        if bodies[2] != o.expectedDoneSummary { reasons.append("the done notification said \"\(bodies[2])\", expected \"\(o.expectedDoneSummary)\"") }
        return reasons
    }

    private static func taskDifferences(_ o: BackgroundObservation) -> [String] {
        var reasons: [String] = []
        if o.submissions.count != expectedBackgroundSubmissions {
            reasons.append("\(o.submissions.count) submissions, expected \(expectedBackgroundSubmissions)")
        }
        if Set(o.submissions).count != o.submissions.count {
            reasons.append("a task identifier was submitted twice: \(o.submissions)")
        }
        if o.completions.map(\.id).sorted() != o.submissions.sorted() {
            reasons.append("the submissions \(o.submissions) were not each completed exactly once: completed \(o.completions.map(\.id))")
        }
        for completion in o.completions where !completion.success {
            reasons.append("task \(completion.id) completed unsuccessfully")
        }
        return reasons
    }
}
