import Foundation
import Testing
@testable import EditRunKit

@Suite struct PickDeliveryTests {
    private let file = URL(filePath: "/tmp/a.p12")

    @Test func aPickIsDeliveredOnceThePickerIsGone() {
        var d = PickDelivery()
        #expect(d.picked([file]) == nil)
        #expect(d.dismissed() == .finish([file]))
    }

    @Test func aPickReportedAfterDismissalIsStillDelivered() {
        var d = PickDelivery()
        #expect(d.dismissed() == .startGrace)
        #expect(d.picked([file]) == .finish([file]))
    }

    @Test func cancellingClosesWithNothingToReport() {
        var d = PickDelivery()
        #expect(d.dismissed() == .startGrace)
        #expect(d.cancelled() == .finish([]))
    }

    @Test func aPickerThatNeverReportsIsReleasedAsCancelledAfterTheGracePeriod() {
        var d = PickDelivery()
        #expect(d.dismissed() == .startGrace)
        #expect(d.graceElapsed() == .finish([]))
    }

    @Test func aCopyThatFinishesAfterTheGracePeriodIsStillDelivered() {
        var d = PickDelivery()
        _ = d.dismissed()
        _ = d.graceElapsed()
        #expect(d.picked([file]) == .finish([file]))
        #expect(d.picked([file]) == nil)
    }

    @Test func aGracePeriodThatEndsAfterTheReportDoesNothing() {
        var d = PickDelivery()
        _ = d.dismissed()
        _ = d.picked([file])
        #expect(d.graceElapsed() == nil)
    }

    @Test func aLateCancelAfterReleaseDoesNothing() {
        var d = PickDelivery()
        _ = d.dismissed()
        _ = d.graceElapsed()
        #expect(d.cancelled() == nil)
    }

    @Test func aGracePeriodBeforeDismissalDoesNothing() {
        var d = PickDelivery()
        #expect(d.graceElapsed() == nil)
    }
}
