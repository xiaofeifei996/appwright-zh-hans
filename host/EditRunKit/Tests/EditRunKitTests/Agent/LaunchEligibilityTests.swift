import Testing
@testable import EditRunKit

@Suite struct LaunchEligibilityTests {
    @Test func startsIneligible() {
        #expect(!LaunchEligibility().isEligible)
    }

    @Test func aSuccessfulBuildIsEligibleUntilConsumed() {
        var e = LaunchEligibility()
        e.attemptStarted()
        e.attemptFinished(succeeded: true)
        #expect(e.isEligible)
        e.consumed()
        #expect(!e.isEligible)
    }

    @Test func aFailedBuildIsNotEligible() {
        var e = LaunchEligibility()
        e.attemptStarted()
        e.attemptFinished(succeeded: false)
        #expect(!e.isEligible)
    }

    @Test func aNewAttemptInvalidatesTheEarlierSuccessImmediately() {
        var e = LaunchEligibility()
        e.attemptStarted(); e.attemptFinished(succeeded: true)
        e.attemptStarted()
        #expect(!e.isEligible)
    }

    @Test func aBusyOrUnavailableAttemptLeavesNothingToHandOff() {
        var e = LaunchEligibility()
        e.attemptStarted(); e.attemptFinished(succeeded: true)
        e.attemptStarted(); e.attemptFinished(succeeded: false) // the busy / refused attempt
        #expect(!e.isEligible)
    }

    @Test func aRefusedAttemptThatNeverFinishesAlsoInvalidates() {
        var e = LaunchEligibility()
        e.attemptStarted(); e.attemptFinished(succeeded: true)
        e.attemptStarted() // refused up front: no finish call
        #expect(!e.isEligible)
    }
}
