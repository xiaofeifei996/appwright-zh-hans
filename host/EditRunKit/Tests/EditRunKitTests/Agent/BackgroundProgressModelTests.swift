import Testing
@testable import EditRunKit

@Suite struct BackgroundProgressModelTests {
    private static let unit = BackgroundProgressModel.unitsPerTurn

    @Test func totalIsTurnCapTimesUnitsPerTurn() {
        #expect(BackgroundProgressModel(turnCap: 40).reading() == .determinate(completed: 0, total: 40 * Self.unit))
    }
    @Test func subUnitsAdvanceByOneAndStopOneBelowTheNextTurn() {
        var model = BackgroundProgressModel(turnCap: 40)
        for _ in 0..<(Self.unit + 50) { model = model.ticked() }
        #expect(model.reading() == .determinate(completed: Self.unit - 1, total: 40 * Self.unit))
    }
    @Test func aTurnHasRoomForTenMinutesOfOneSecondTicks() {
        #expect(Self.unit > 600)
    }
    @Test func aNewTurnResetsSubUnitsAndCountsWholeTurns() {
        let model = BackgroundProgressModel(turnCap: 40).startingTurn(1).ticked().ticked().startingTurn(3).ticked()
        #expect(model.reading() == .determinate(completed: 2 * Self.unit + 1, total: 40 * Self.unit))
    }
    @Test func completedNeverDecreasesAcrossAnEventSequence() {
        var model = BackgroundProgressModel(turnCap: 10)
        var last = 0
        let events: [(BackgroundProgressModel) -> BackgroundProgressModel] = [
            { $0.ticked() }, { $0.ticked() }, { $0.startingTurn(1) }, { $0.ticked() },
            { $0.startingTurn(1) }, { $0.startingTurn(0) }, { $0.startingTurn(2) },
        ]
        for event in events {
            model = event(model)
            guard case .determinate(let completed, _) = model.reading() else { Issue.record("indeterminate"); return }
            #expect(completed >= last)
            last = completed
        }
    }
    @Test func aResumedRequestContinuesFromItsSavedTurns() {
        let model = BackgroundProgressModel(turnCap: 40, turns: 12).ticked()
        #expect(model.reading() == .determinate(completed: 11 * Self.unit + 1, total: 40 * Self.unit))
    }
    @Test func completedNeverExceedsTotal() {
        let model = BackgroundProgressModel(turnCap: 2).startingTurn(5).ticked()
        #expect(model.reading() == .determinate(completed: 2 * Self.unit, total: 2 * Self.unit))
    }
    @Test func indeterminateDuringBuildsOnlyWhenSwitchedOn() {
        #expect(BackgroundProgressModel(turnCap: 40).reading(isBuilding: true) == .determinate(completed: 0, total: 40 * Self.unit))
        let on = BackgroundProgressModel(turnCap: 40, indeterminateDuringBuilds: true)
        #expect(on.reading(isBuilding: true) == .indeterminate)
        #expect(on.reading(isBuilding: false) == .determinate(completed: 0, total: 40 * Self.unit))
    }
    @Test func theFinalTurnStaysBelowTheTotalAndKeepsAdvancing() {
        let start = BackgroundProgressModel(turnCap: 40).startingTurn(40)
        let ticked = start.ticked()
        guard case .determinate(let a, let total) = start.reading(), case .determinate(let b, _) = ticked.reading() else {
            Issue.record("indeterminate"); return
        }
        #expect(a < total); #expect(b < total); #expect(b > a)
    }
}
