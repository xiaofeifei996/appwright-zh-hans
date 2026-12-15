import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite struct WelcomeFlowTests {
    /// A private defaults domain per test, so nothing leaks between tests or into the app's own defaults.
    private let defaults: UserDefaults

    init() {
        let suite = "WelcomeFlowTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func flow() -> WelcomeFlow { WelcomeFlow(storage: defaults) }

    // MARK: Whether it shows

    @Test func aFreshInstallShowsTheFlow() {
        let flow = flow()
        #expect(flow.presentIfFirstRun(hasProjects: false, hasAgentKey: false))
        #expect(flow.isPresented)
        #expect(flow.path.isEmpty)
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func anExistingUserNeverSeesIt(hasProjects: Bool, hasAgentKey: Bool) {
        #expect(!flow().presentIfFirstRun(hasProjects: hasProjects, hasAgentKey: hasAgentKey))
        // Deleting every project (or the key) later doesn't turn them into a new user.
        let later = flow()
        #expect(!later.presentIfFirstRun(hasProjects: false, hasAgentKey: false))
        #expect(!later.isPresented)
    }

    @Test func aFlowThatWasShownButNeverAnsweredShowsAgain() {
        _ = flow().presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        #expect(flow().presentIfFirstRun(hasProjects: false, hasAgentKey: false))
    }

    // MARK: Moving through it

    @Test func continueThenLeavingTheSDKStepReachesTheAgentStep() {
        let flow = flow()
        _ = flow.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        flow.continueFromWelcome()
        #expect(flow.path == [.sdk])
        flow.leaveSDKStep()
        #expect(flow.path == [.sdk, .agent])
    }

    @Test func laterOnTheSDKStepNeverReshowsTheFlow() {
        let flow = flow()
        _ = flow.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        flow.continueFromWelcome()
        flow.leaveSDKStep()
        #expect(!self.flow().presentIfFirstRun(hasProjects: false, hasAgentKey: false))
    }

    @Test func notNowEndsTheFlowAndNeverReshowsIt() {
        let flow = flow()
        _ = flow.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        flow.continueFromWelcome()
        flow.leaveSDKStep()
        flow.finish()
        #expect(!flow.isPresented)
        #expect(!self.flow().presentIfFirstRun(hasProjects: false, hasAgentKey: false))
    }

    @Test func dismissingFromTheFirstStepAlsoCounts() {
        let flow = flow()
        _ = flow.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        flow.finish()
        #expect(!self.flow().presentIfFirstRun(hasProjects: false, hasAgentKey: false))
    }

    // MARK: Step buttons

    @Test(arguments: [
        (SDKSetupModel.Phase.missing, WelcomeFlow.SDKStepAction.later),
        (.outdated(version: "27.1"), .later),
        (.failed(.download(.sessionExpired)), .later),
        (.downloading(completed: 1, total: 2, isPaused: false), .continue),
        (.downloading(completed: 1, total: 2, isPaused: true), .continue),
        (.importing(completed: 1, total: 2), .continue),
        (.installed(version: nil, bytes: 1), .continue),
    ])
    func theSDKStepSaysLaterUntilADownloadStarts(phase: SDKSetupModel.Phase, action: WelcomeFlow.SDKStepAction) {
        #expect(WelcomeFlow.SDKStepAction(phase) == action)
    }

    @Test func theStepButtonsReadAsTheSpecSays() {
        #expect(WelcomeFlow.SDKStepAction.later.title == "Later")
        #expect(WelcomeFlow.SDKStepAction.continue.title == "Continue")
        #expect(WelcomeFlow.AgentStepAction(hasAgentKey: false) == .notNow)
        #expect(WelcomeFlow.AgentStepAction(hasAgentKey: true) == .done)
        #expect(WelcomeFlow.AgentStepAction.notNow.title == "Not now")
        #expect(WelcomeFlow.AgentStepAction.done.title == "Done")
    }

    // MARK: Providers

    @Test func theProviderListFollowsSettingsOrderWithoutFavourites() {
        let choices = AgentProviderChoice.all
        #expect(choices.map(\.provider) == [.anthropic] + ProvidersSettingsModel.keyedProviders + [.custom])
        #expect(choices.map(\.title) == ["Anthropic", "OpenAI", "DeepSeek", "OpenRouter", "Custom server"])
        #expect(choices.allSatisfy { !$0.detail.isEmpty })
        let words = ["recommend", "best", "popular", "default"]
        #expect(choices.allSatisfy { choice in !words.contains { choice.detail.localizedCaseInsensitiveContains($0) } })
    }
}
