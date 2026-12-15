import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite final class WhatsNewFlowTests {
    private let suite = "WhatsNewFlowTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    private static func entry(_ build: Int) -> WhatsNew.Entry {
        .init(build: build, title: "Version 1.0 (\(build))",
              features: [.init(symbol: "sparkles", title: "Feature \(build)", detail: "Detail.")])
    }

    private static let entries = [entry(55), entry(53), entry(50)]

    private func flow(build: Int, welcomeCompleted: Bool = true) -> WhatsNewFlow {
        defaults.set(welcomeCompleted, forKey: WelcomeFlow.completedKey)
        return WhatsNewFlow(entries: Self.entries, currentBuild: build, storage: defaults)
    }

    private func builds(_ flow: WhatsNewFlow) -> [Int] { flow.pending().map(\.build) }

    @Test func aFreshInstallShowsNothing() {
        #expect(builds(flow(build: 53, welcomeCompleted: false)).isEmpty)
    }

    @Test func anUpgradeFromTheBaselineShowsTheNewEntry() {
        #expect(WhatsNew.baselineBuild == 52)
        #expect(builds(flow(build: 53)) == [53])
    }

    @Test func skippingVersionsShowsEveryMissedEntryNewestFirst() {
        defaults.set(49, forKey: WhatsNewFlow.lastSeenKey)
        #expect(builds(flow(build: 55)) == [55, 53, 50])
    }

    @Test func theSameBuildShowsNothingAfterItWasSeen() {
        let first = flow(build: 53)
        first.markSeen()
        #expect(builds(flow(build: 53)).isEmpty)
    }

    @Test func aDowngradeShowsNothingAndKeepsLastSeen() {
        defaults.set(55, forKey: WhatsNewFlow.lastSeenKey)
        let older = flow(build: 53)
        #expect(builds(older).isEmpty)
        older.markSeen()
        #expect(defaults.integer(forKey: WhatsNewFlow.lastSeenKey) == 55)
    }

    @Test func aHotfixWithNoEntryShowsNothingAndAdvancesLastSeen() {
        defaults.set(53, forKey: WhatsNewFlow.lastSeenKey)
        let hotfix = flow(build: 54)
        #expect(builds(hotfix).isEmpty)
        hotfix.markSeen()
        #expect(defaults.integer(forKey: WhatsNewFlow.lastSeenKey) == 54)
        // A later build with an entry shows only that entry, never one already skipped past.
        #expect(builds(flow(build: 55)) == [55])
    }

    @Test func finishingTheWelcomeMarksTheCurrentBuildSeen() {
        defaults.removeObject(forKey: WelcomeFlow.completedKey)
        let welcome = WelcomeFlow(storage: defaults, onFinish: { WhatsNewFlow(entries: Self.entries, currentBuild: 53, storage: self.defaults).markSeen() })
        _ = welcome.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
        welcome.finish()
        #expect(builds(flow(build: 53)).isEmpty)
        #expect(builds(flow(build: 55)) == [55])
    }

    @Test func theShippedEntriesFollowTheRules() {
        let all = WhatsNew.entries
        #expect(all.allSatisfy { (1...4).contains($0.features.count) })
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.build > $1.build })
        #expect(all.allSatisfy { $0.build > WhatsNew.baselineBuild })
    }
}
