import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentSteerFollowUpTests {
    private let notes = [QueuedNote(text: "first"), QueuedNote(text: "second")]

    @Test(arguments: [AgentRunner.Outcome.succeeded(launched: true), .succeeded(launched: false), .answered, .endedWithoutBuild])
    func textLeftWhenTheRunEndedWellIsSentAsTheNextRequestInOrder(outcome: AgentRunner.Outcome) {
        #expect(AgentSteerFollowUp.after(outcome, leaving: notes) == .send("first\n\nsecond"))
    }

    @Test(arguments: [AgentRunner.Outcome.cancelled, .apiError("x"), .turnLimit, .failedBuilds([]), .newChatNeeded(detail: nil),
                      .contextFull, .refused(category: nil), .needsKey, .buildUnavailable("x")])
    func textLeftWhenTheRunDidNotFinishGoesBackToTheComposer(outcome: AgentRunner.Outcome) {
        #expect(AgentSteerFollowUp.after(outcome, leaving: notes) == .returnToComposer("first\n\nsecond"))
    }

    @Test func aRunThatNeverProducedAnOutcomeReturnsTheTextAndNothingQueuedDoesNothing() {
        #expect(AgentSteerFollowUp.after(nil, leaving: notes) == .returnToComposer("first\n\nsecond"))
        #expect(AgentSteerFollowUp.after(.answered, leaving: []) == .none)
    }
}
