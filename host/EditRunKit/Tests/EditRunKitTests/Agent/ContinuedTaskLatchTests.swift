import Testing
@testable import EditRunKit

@Suite struct ContinuedTaskLatchTests {
    @Test func completingAfterTheTaskArrivedFinishesItOnce() {
        let latch = ContinuedTaskLatch()
        #expect(latch.attach() == nil)
        #expect(latch.complete(success: true) == true)
        #expect(latch.complete(success: false) == nil)
        #expect(latch.expire() == false)
    }
    @Test func completingBeforeTheTaskArrivesFinishesItTheMomentItDoes() {
        let latch = ContinuedTaskLatch()
        #expect(latch.complete(success: false) == nil)
        #expect(latch.attach() == false)
        #expect(latch.complete(success: true) == nil)
        #expect(latch.expire() == false)
    }
    @Test func theFirstCompletionBeforeArrivalWins() {
        let latch = ContinuedTaskLatch()
        _ = latch.complete(success: true)
        _ = latch.complete(success: false)
        #expect(latch.attach() == true)
    }
    @Test func anExpiryFinishesTheTaskUnlessItWasAlreadyFinished() {
        let latch = ContinuedTaskLatch()
        _ = latch.attach()
        #expect(latch.expire() == true)
        #expect(latch.complete(success: true) == nil)
    }
    @Test func anExpiryBeforeArrivalDoesNotFinishAnythingWithoutATask() {
        let latch = ContinuedTaskLatch()
        #expect(latch.expire() == false)
        #expect(latch.attach() == nil)
    }
}
