import Testing
@testable import EditRunKit

@MainActor
@Suite struct ShotAwaiterTests {
    /// Counts ticks instead of sleeping; the shot appears at `appearsAtTick` and the app dies at `diesAtTick` (nil: never).
    final class Fake {
        var ticks = 0
        var appearsAtTick: Int?
        var diesAtTick: Int?
        var hasShot: Bool { appearsAtTick.map { ticks >= $0 } ?? false }
        var isAlive: Bool { diesAtTick.map { ticks < $0 } ?? true }
    }

    func wait(_ fake: Fake, graceMs: Int = 750, pollMs: Int = 50) async -> Bool {
        await ShotAwaiter.wait(graceMs: graceMs, pollMs: pollMs, isAlive: { fake.isAlive }, hasShot: { fake.hasShot },
                               tick: { fake.ticks += 1 })
    }

    @Test func returnsAtOnceWhenTheShotIsAlreadyThere() async {
        let fake = Fake(); fake.appearsAtTick = 0
        #expect(await wait(fake))
        #expect(fake.ticks == 0)
    }

    @Test func waitsForALateShotWithinTheGrace() async {
        let fake = Fake(); fake.appearsAtTick = 6
        #expect(await wait(fake))
        #expect(fake.ticks == 6)
    }

    @Test func givesUpAtTheDeadlineWithoutOverrunning() async {
        let fake = Fake()
        #expect(await wait(fake, graceMs: 750, pollMs: 50) == false)
        #expect(fake.ticks == 15)
    }

    @Test func doesNotWaitOnAnAppThatHasExited() async {
        let fake = Fake(); fake.diesAtTick = 0
        #expect(await wait(fake) == false)
        #expect(fake.ticks == 0)
    }

    @Test func aShotWrittenJustBeforeTheAppExitedIsStillFound() async {
        let fake = Fake(); fake.appearsAtTick = 3; fake.diesAtTick = 3
        #expect(await wait(fake))
    }

    @Test func aZeroGraceNeverTicks() async {
        let fake = Fake()
        #expect(await wait(fake, graceMs: 0) == false)
        #expect(fake.ticks == 0)
    }
}
