import Foundation
import Testing
@testable import EditRunKit

@Suite struct AgentStepRunTests {
    private let agentSteps: [AgentRunStep] = [.tap(id: 1, label: "Add"), .shot]

    @Test func theDriversEndDecidesHowTheCheckEnded() {
        #expect(AgentStepRun.end(watch: .windowElapsed, steps: nil) == .windowElapsed)
        #expect(AgentStepRun.end(watch: .windowElapsed, steps: .exited) == .exited)
        #expect(AgentStepRun.end(watch: .windowElapsed, steps: .hidden) == .hidden)
    }

    @Test func theTrailingCaptureIsSplitOffAsTheFinalScreen() {
        let run = GuestStepDriver.Run(results: [
            AgentStepResult(step: agentSteps[0], status: .ok, tree: "a"),
            AgentStepResult(step: .shot, status: .ok, tree: "b"),
            AgentStepResult(step: .shot, status: .ok, tree: "c"),
        ], ended: nil)
        let split = AgentStepRun(run, agentStepCount: 2)
        #expect(split.steps.map(\.tree) == ["a", "b"])
        #expect(split.finalTree == "c")
    }

    @Test func aFinalCaptureThatDidNotRunGivesNoFinalScreen() {
        let run = GuestStepDriver.Run(results: [
            AgentStepResult(step: agentSteps[0], status: .timeout),
            AgentStepResult(step: .shot, status: .notRun),
            AgentStepResult(step: .shot, status: .notRun),
        ], ended: nil)
        let split = AgentStepRun(run, agentStepCount: 2)
        #expect(split.steps.map(\.status) == [.timeout, .notRun])
        #expect(split.finalTree == nil)
    }

    @Test func picturesAreLabelledByTheirStepOrAsTheScreenAfterTheSteps() {
        #expect(AgentStepRun.shotLabel(index: 1, agentStepCount: 2) == "step 2")
        #expect(AgentStepRun.shotLabel(index: 2, agentStepCount: 2) == "after the steps")
    }
}
