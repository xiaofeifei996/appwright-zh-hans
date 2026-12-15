import Testing
@testable import EditRunKit

@Suite struct ExportAvailabilityTests {
    @Test func availableWithABuildAndNoAgentRunning() {
        #expect(ExportAvailability.state(isInstalled: true, isAgentRunning: false) == .available)
    }

    @Test func disabledWithoutABuild() {
        #expect(ExportAvailability.state(isInstalled: false, isAgentRunning: false) == .needsBuild)
    }

    @Test func disabledWhileTheAgentRunsOnTheProject() {
        #expect(ExportAvailability.state(isInstalled: true, isAgentRunning: true) == .agentRunning)
    }

    @Test func noBuildOutranksARunningAgent() {
        #expect(ExportAvailability.state(isInstalled: false, isAgentRunning: true) == .needsBuild)
    }

    @Test func disabledWhileTheGuestAppRuns() {
        let state = ExportAvailability.state(isInstalled: true, isAgentRunning: false, isAppRunning: true)
        #expect(state == .appRunning)
        #expect(!state.isEnabled)
        #expect(state.disabledReason == "Stop the app to export.")
    }

    @Test func agentOutranksARunningApp() {
        #expect(ExportAvailability.state(isInstalled: true, isAgentRunning: true, isAppRunning: true) == .agentRunning)
    }

    @Test func onlyAvailableIsEnabled() {
        #expect(!ExportAvailability.appRunning.isEnabled)
        #expect(ExportAvailability.available.isEnabled)
        #expect(!ExportAvailability.needsBuild.isEnabled)
        #expect(!ExportAvailability.agentRunning.isEnabled)
    }
}
