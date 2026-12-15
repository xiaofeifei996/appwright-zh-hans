import Testing
import AgentActivityModel
@testable import EditRunKit

@Suite struct AgentActivityPolicyTests {
    /// Option (a): our Live Activity shows for every phase, alongside the system's task activity.
    @Test(arguments: [AgentActivityState.Phase.thinking, .editing, .building, .asking, .readyToTest, .done, .failed, .stopped])
    func ourActivityShowsForEveryPhase(phase: AgentActivityState.Phase) {
        #expect(AgentActivityPolicy.showsOurActivity(for: phase))
    }
}
