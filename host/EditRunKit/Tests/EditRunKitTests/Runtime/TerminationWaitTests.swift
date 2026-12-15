import Testing
@testable import EditRunKit

@MainActor
@Suite struct TerminationWaitTests {
    /// Counts ticks instead of sleeping; `exitsAtTick` is when the guest's exit is confirmed (nil: never).
    final class Fake {
        var ticks = 0
        var kills = 0
        var exitsAtTick: Int?
        var isConfirmed: Bool { exitsAtTick.map { ticks >= $0 } ?? false }
    }

    func run(_ fake: Fake, terminateTicks: Int = 5, killTicks: Int = 3) async -> TerminationWait.Result {
        await TerminationWait.run(
            terminateTicks: terminateTicks, killTicks: killTicks,
            isConfirmed: { fake.isConfirmed }, kill: { fake.kills += 1 }, tick: { fake.ticks += 1 })
    }

    @Test func returnsAtOnceWhenAlreadyGone() async {
        let fake = Fake(); fake.exitsAtTick = 0
        #expect(await run(fake) == .confirmed)
        #expect(fake.ticks == 0 && fake.kills == 0)
    }

    @Test func waitsForTheExitWithoutKillingWhileItArrivesInTime() async {
        let fake = Fake(); fake.exitsAtTick = 4
        #expect(await run(fake) == .confirmed)
        #expect(fake.kills == 0)
    }

    @Test func killsOnceAfterTheTerminateWindowAndStillWaitsForConfirmation() async {
        let fake = Fake(); fake.exitsAtTick = 7
        #expect(await run(fake) == .confirmed)
        #expect(fake.kills == 1)
    }

    @Test func aKillIsNotTreatedAsAnExit() async {
        // SIGKILL sent, no exit ever confirmed: fail after the capped wait, don't hang and don't pretend.
        let fake = Fake()
        #expect(await run(fake) == .timedOut)
        #expect(fake.kills == 1)
        #expect(fake.ticks == 5 + 3)
    }
}
