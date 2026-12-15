import Testing
@testable import EditRunKit

@Suite struct BuildLaunchLedgerTests {
    @Test func aBuildCanBeHandedOffOnceAndOnlyIfItSucceeded() {
        var ledger = BuildLaunchLedger()
        let unknown = ledger.consume(1)
        ledger.recordSuccess(1)
        let first = ledger.consume(1)
        let second = ledger.consume(1)
        #expect(!unknown, "an unknown build has nothing to hand off")
        #expect(first)
        #expect(!second, "a second handoff of the same build must not run")
    }

    @Test func anotherProjectsBuildInBetweenDoesNotChangeWhatIsHandedOff() {
        var ledger = BuildLaunchLedger()
        ledger.recordSuccess(10)   // this request's final build
        ledger.recordSuccess(11)   // another project's Build & Run lands afterwards
        let own = ledger.consume(10)
        let neverBuilt = ledger.consume(12)
        #expect(own, "the request still gets exactly its own build")
        #expect(ledger.isPending(11), "and the other build is untouched")
        #expect(!neverBuilt, "a build that never succeeded is never handed off")
    }

    @Test func onlyTheMostRecentBuildsAreRemembered() {
        var ledger = BuildLaunchLedger(limit: 3)
        for id in 1...5 { ledger.recordSuccess(id) }
        #expect(!ledger.isPending(1) && !ledger.isPending(2))
        #expect([3, 4, 5].allSatisfy(ledger.isPending))
    }
}
