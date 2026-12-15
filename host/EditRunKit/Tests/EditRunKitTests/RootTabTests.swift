import Testing
import Foundation
@testable import EditRunKit

@Suite struct RootTabTests {
    @Test func opensOnAppsNormally() {
        #expect(RootTab.initial(scenarioIsActive: false, scenarioTab: nil) == .apps)
    }

    /// The e2e and demo scenarios put a project on the Projects tab's navigation stack; it must be visible.
    @Test func scenariosLandOnProjectsUnlessTheyAskOtherwise() {
        #expect(RootTab.initial(scenarioIsActive: true, scenarioTab: nil) == .projects)
        #expect(RootTab.initial(scenarioIsActive: true, scenarioTab: .apps) == .apps)
    }

    @Test func aTabRequestIsIgnoredWithoutAScenario() {
        #expect(RootTab.initial(scenarioIsActive: false, scenarioTab: .projects) == .apps)
    }
}
