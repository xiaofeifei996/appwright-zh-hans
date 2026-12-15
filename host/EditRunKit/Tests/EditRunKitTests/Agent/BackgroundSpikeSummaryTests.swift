import Testing
@testable import EditRunKit

private func ev(_ t: Double, _ kind: BackgroundSpikeEvent.Kind, _ app: BackgroundSpikeEvent.AppState = .foreground,
                value: Double? = nil, mb: Double? = nil, detail: String? = nil) -> BackgroundSpikeEvent {
    BackgroundSpikeEvent(t: t, kind: kind, app: app, value: value, footprintMB: mb, detail: detail)
}

struct BackgroundSpikeSummaryTests {
    @Test func foregroundOnlyRunFinishesWithNoBackgroundTime() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted), ev(5, .buildFinished, value: 4, mb: 300), ev(9, .buildFinished, value: 6, mb: 320),
            ev(10, .activityUpdate), ev(12, .finish),
        ])
        #expect(s.submitted)
        #expect(s.refusedReason == nil)
        #expect(s.bgSurvivalSeconds == 0)
        #expect(s.fgBuildMedian == 5)
        #expect(s.bgBuildMedian == nil)
        #expect(s.expiredAt == nil)
        #expect(!s.killed)
        #expect(s.activityUpdates == 1)
        #expect(s.peakFootprintMB == 320)
    }

    @Test func backgroundRunThatExpiresReportsSurvivalUpToExpiry() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted), ev(10, .phase, .background), ev(30, .buildFinished, .background, value: 8, mb: 500),
            ev(70, .expired, .background), ev(75, .finish, .background),
        ])
        #expect(s.bgSurvivalSeconds == 60)
        #expect(s.expiredAt == 70)
        #expect(s.bgBuildMedian == 8)
        #expect(!s.killed)
    }

    @Test func runWithoutFinishEventIsKilledAndSurvivalRunsToLastEvent() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted), ev(10, .phase, .background), ev(50, .buildFinished, .background, value: 9, mb: 900),
        ])
        #expect(s.killed)
        #expect(s.bgSurvivalSeconds == 40)
        #expect(s.peakFootprintMB == 900)
    }

    @Test func refusedSubmitKeepsReasonAndNotSubmitted() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitRefused, detail: "BGTaskSchedulerErrorDomain 1"), ev(1, .finish),
        ])
        #expect(!s.submitted)
        #expect(s.refusedReason == "BGTaskSchedulerErrorDomain 1")
        #expect(!s.killed)
    }

    @Test func buildMediansAreSplitByAppState() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted),
            ev(1, .buildFinished, .foreground, value: 2), ev(2, .buildFinished, .foreground, value: 4),
            ev(3, .buildFinished, .background, value: 10), ev(4, .buildFinished, .background, value: 20),
            ev(5, .buildFinished, .background, value: 12), ev(6, .finish),
        ])
        #expect(s.fgBuildMedian == 3)
        #expect(s.bgBuildMedian == 12)
    }

    @Test func emptyLogIsKilledNotSubmitted() {
        let s = BackgroundSpikeSummary.summarize([])
        #expect(s.killed)
        #expect(!s.submitted)
        #expect(s.bgSurvivalSeconds == 0)
    }

    @Test func survivalStopsAtTaskCompletionNotAtThePauseOrSecondRequest() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted), ev(10, .phase, .background), ev(70, .taskCompleted, .background, detail: "pause"),
            ev(200, .phase, .foreground), ev(260, .taskCompleted), ev(261, .finish),
        ])
        #expect(s.bgSurvivalSeconds == 60)
    }

    @Test func survivalStopsWhenTheAppReturnsToForeground() {
        let s = BackgroundSpikeSummary.summarize([
            ev(0, .submitted), ev(10, .phase, .background), ev(45, .phase, .foreground), ev(100, .finish),
        ])
        #expect(s.bgSurvivalSeconds == 35)
    }
}
