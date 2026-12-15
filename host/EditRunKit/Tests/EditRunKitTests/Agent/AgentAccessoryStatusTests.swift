import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentAccessoryStatusTests {
    private let id = UUID()

    @Test func anIdleChatShowsNothing() {
        #expect(AgentAccessoryStatus(projectID: id, projectName: "Weather Card", isRunning: false, phase: nil,
                                     questionCount: 0) == nil)
    }

    @Test func aRunningRequestSaysWhatTheAgentIsDoing() throws {
        let status = try #require(AgentAccessoryStatus(projectID: id, projectName: "Weather Card", isRunning: true,
                                                       phase: .building, questionCount: 0))
        #expect(status.kind == .working)
        #expect(status.detail == "Building")
        #expect(status.accessibilityLabel == "Weather Card, agent building")
    }

    @Test func aRunnerNotStartedYetSaysStarting() throws {
        let status = try #require(AgentAccessoryStatus(projectID: id, projectName: "Counter", isRunning: true,
                                                       phase: nil, questionCount: 0))
        #expect(status.detail == "Starting")
    }

    @Test(arguments: [(1, "1 question"), (2, "2 questions")])
    func waitingQuestionsAreCounted(count: Int, detail: String) throws {
        // A batch restored after a relaunch waits with no request running.
        let status = try #require(AgentAccessoryStatus(projectID: id, projectName: "Weather Card", isRunning: false,
                                                       phase: nil, questionCount: count))
        #expect(status.kind == .asking)
        #expect(status.detail == detail)
    }

    @Test func questionsComeBeforeAnotherProjectsWork() {
        let working = AgentAccessoryStatus(projectID: UUID(), projectName: "Alpha", isRunning: true, phase: .thinking(turn: 1),
                                           questionCount: 0)
        let asking = AgentAccessoryStatus(projectID: UUID(), projectName: "Zulu", isRunning: true, phase: nil,
                                          questionCount: 1)
        #expect(AgentAccessoryStatus.prominent([working, asking].compactMap { $0 }) == asking)
        #expect(AgentAccessoryStatus.prominent([]) == nil)
    }
}
