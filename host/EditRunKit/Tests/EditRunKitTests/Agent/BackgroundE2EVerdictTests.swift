import Testing
import Foundation
import AgentActivityModel
@testable import EditRunKit

@Suite struct BackgroundE2EVerdictTests {
    private typealias Observation = AgentChatE2EVerdict.BackgroundObservation
    private static let summary = "Done: the counter builds and runs."

    private static func passing() -> Observation {
        Observation(
            activityPhases: [.thinking, .asking, .thinking, .editing, .building, .thinking, .readyToTest, .thinking, .done],
            activityEndedWith: .done,
            notificationBodies: ["1 question needs your answer", "Ready for you to test", summary],
            submissions: ["agent.p.1", "agent.p.2", "agent.p.3"],
            completions: [.init(id: "agent.p.1", success: true), .init(id: "agent.p.2", success: true),
                          .init(id: "agent.p.3", success: true)],
            requestOutcomes: ["succeeded"], turnNumbersInSummary: [1, 2, 3, 4, 5], expectedDoneSummary: summary)
    }

    private func reasons(_ change: (inout Observation) -> Void) -> [String] {
        var o = Self.passing()
        change(&o)
        return AgentChatE2EVerdict.evaluate(background: o).reasons
    }

    @Test func aCompleteBackgroundRunPasses() {
        let verdict = AgentChatE2EVerdict.evaluate(background: Self.passing())
        #expect(verdict.pass && verdict.reasons.isEmpty)
    }

    @Test func buildAndEditPhasesAreNoise_butTheThinkingAskingReadyDoneSequenceIsExact() {
        #expect(reasons { $0.activityPhases = [.thinking, .asking, .readyToTest, .thinking, .done] }.contains { $0.contains("phase") })
        #expect(reasons { $0.activityPhases.removeAll { $0 == .asking } }.contains { $0.contains("phase") })
        #expect(reasons { $0.activityPhases.append(.failed) }.contains { $0.contains("phase") })
    }

    @Test func aBuildingPhaseMustShowBetweenTheSecondThinkingAndReadyToTest() {
        #expect(reasons { $0.activityPhases.removeAll { $0 == .building } }.contains { $0.contains("building") })
        // A build before the question doesn't count: the second turn is the one that builds.
        #expect(reasons {
            $0.activityPhases = [.thinking, .building, .asking, .thinking, .editing, .readyToTest, .thinking, .done]
        }.contains { $0.contains("building") })
    }

    @Test func theActivityMustEndAsDone() {
        #expect(reasons { $0.activityEndedWith = .stopped }.contains { $0.contains("ended") })
        #expect(reasons { $0.activityEndedWith = nil }.contains { $0.contains("ended") })
    }

    @Test func exactlyThreeNotificationsInOrder() {
        #expect(reasons { $0.notificationBodies.removeLast() }.contains { $0.contains("notifications") })
        #expect(reasons { $0.notificationBodies.append("extra") }.contains { $0.contains("notifications") })
        #expect(reasons { $0.notificationBodies.swapAt(0, 1) }.contains { $0.contains("notification") })
        #expect(reasons { $0.notificationBodies[2] = "something else" }.contains { $0.contains("done notification") })
        #expect(reasons { $0.notificationBodies[0] = "2 questions need your answer" }.contains { $0.contains("notification 1") })
        #expect(reasons { $0.notificationBodies[1] = "Ready to test, probably" }.contains { $0.contains("notification 2") })
    }

    @Test func everySubmissionIsCompletedOnceAndIdentifiersAreUnique() {
        #expect(reasons { $0.completions.removeLast() }.contains { $0.contains("completed") })
        #expect(reasons { $0.completions[0] = .init(id: "agent.p.9", success: true) }.contains { $0.contains("completed") })
        #expect(reasons { $0.submissions[1] = "agent.p.1" }.contains { $0.contains("identifier") })
        #expect(reasons { $0.submissions = ["agent.p.1"]; $0.completions = [$0.completions[0]] }.contains { $0.contains("submissions") })
    }

    @Test func aTaskCompletedUnsuccessfullyFails() {
        #expect(reasons { $0.completions[2] = .init(id: "agent.p.3", success: false) }.contains { $0.contains("unsuccessful") })
    }

    @Test func oneRequestSummaryWithContinuousTurnsAcrossThePauses() {
        #expect(reasons { $0.requestOutcomes = ["succeeded", "succeeded"] }.contains { $0.contains("request") })
        #expect(reasons { $0.requestOutcomes = ["cancelled"] }.contains { $0.contains("cancelled") })
        #expect(reasons { $0.turnNumbersInSummary = [1, 2, 4, 5] }.contains { $0.contains("turn") })
        #expect(reasons { $0.turnNumbersInSummary = [1, 2, 1, 2] }.contains { $0.contains("turn") })
    }
}
