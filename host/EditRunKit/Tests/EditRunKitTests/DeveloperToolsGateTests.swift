import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite struct DeveloperToolsGateTests {
    /// A private defaults domain per test, so nothing leaks between tests or into the app's own defaults.
    private let defaults: UserDefaults

    init() {
        let suite = "DeveloperToolsGateTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func tap(_ gate: DeveloperToolsGate, times: Int) -> [Bool] {
        (0..<times).map { _ in gate.registerVersionTap() }
    }

    @Test func fewerThanSevenTapsDoNothing() {
        let gate = DeveloperToolsGate(storage: defaults, isAlwaysVisible: false)
        #expect(tap(gate, times: DeveloperToolsGate.tapsToUnlock - 1).allSatisfy { !$0 })
        #expect(!gate.isVisible)
    }

    @Test func theSeventhTapUnlocksAndSaysSo() {
        let gate = DeveloperToolsGate(storage: defaults, isAlwaysVisible: false)
        let results = tap(gate, times: DeveloperToolsGate.tapsToUnlock)
        #expect(results.last == true)
        #expect(results.dropLast().allSatisfy { !$0 })
        #expect(gate.isVisible)
    }

    @Test func tapsAfterUnlockingAreIgnored() {
        let gate = DeveloperToolsGate(storage: defaults, isAlwaysVisible: false)
        _ = tap(gate, times: DeveloperToolsGate.tapsToUnlock)
        #expect(tap(gate, times: DeveloperToolsGate.tapsToUnlock).allSatisfy { !$0 })
    }

    @Test func theUnlockSurvivesARelaunch() {
        _ = tap(DeveloperToolsGate(storage: defaults, isAlwaysVisible: false), times: DeveloperToolsGate.tapsToUnlock)
        #expect(DeveloperToolsGate(storage: defaults, isAlwaysVisible: false).isVisible)
    }

    @Test func hidingRelocksAndNeedsSevenTapsAgain() {
        let gate = DeveloperToolsGate(storage: defaults, isAlwaysVisible: false)
        _ = tap(gate, times: DeveloperToolsGate.tapsToUnlock)
        gate.lock()
        #expect(!gate.isVisible)
        #expect(!DeveloperToolsGate(storage: defaults, isAlwaysVisible: false).isVisible)
        #expect(!tap(gate, times: DeveloperToolsGate.tapsToUnlock - 1).contains(true))
        #expect(gate.registerVersionTap())
    }

    @Test func debugBuildsAlwaysShowTheToolsAndIgnoreTaps() {
        let gate = DeveloperToolsGate(storage: defaults, isAlwaysVisible: true)
        #expect(gate.isVisible)
        #expect(!tap(gate, times: DeveloperToolsGate.tapsToUnlock).contains(true))
        #expect(!DeveloperToolsGate(storage: defaults, isAlwaysVisible: false).isVisible)
    }
}
