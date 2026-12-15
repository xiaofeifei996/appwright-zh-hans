import Testing
import Foundation
import AgentActivityModel
@testable import EditRunKit

@MainActor private final class Harness {
    var now = Date(timeIntervalSince1970: 1000)
    var sent: [AgentActivityState] = []
    private var timers: [(id: Int, at: Date, action: @MainActor () -> Void)] = []
    private var nextID = 0
    lazy var coalescer = ActivityUpdateCoalescer(
        interval: 1, now: { [unowned self] in now },
        schedule: { [unowned self] delay, action in
            nextID += 1; let id = nextID
            timers.append((id, now.addingTimeInterval(delay), action))
            return { [weak self] in self?.timers.removeAll { $0.id == id } }
        },
        send: { [unowned self] in sent.append($0) })

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        let due = timers.filter { $0.at <= now }
        timers.removeAll { $0.at <= now }
        due.forEach { $0.action() }
    }
    var pendingTimers: Int { timers.count }
}

@MainActor @Suite struct ActivityUpdateCoalescerTests {
    private func s(_ phase: AgentActivityState.Phase, _ line: String = "") -> AgentActivityState {
        .init(phase: phase, turnsUsed: 1, turnCap: 40, line: line)
    }

    @Test func submitNowSendsWithinTheIntervalAndDropsWhatWasHeldBack() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(0.2); h.coalescer.submit(s(.building, "b"))
        h.coalescer.submitNow(s(.asking))
        #expect(h.sent == [s(.thinking), s(.asking)])
        #expect(h.pendingTimers == 0)
        h.advance(5)
        #expect(h.sent.count == 2)
    }
    @Test func submitNowSendsNothingTwiceAndNothingAfterAFinalState() {
        let h = Harness()
        h.coalescer.submit(s(.asking))
        h.coalescer.submitNow(s(.asking))
        #expect(h.sent == [s(.asking)])
        h.coalescer.submit(s(.done))
        h.coalescer.submitNow(s(.asking))
        #expect(h.sent == [s(.asking), s(.done)])
    }
    @Test func firstUpdateIsSentAtOnce() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        #expect(h.sent == [s(.thinking)])
    }
    @Test func updatesWithinTheIntervalCollapseToTheLatestAtTheBoundary() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(0.2); h.coalescer.submit(s(.editing, "a"))
        h.advance(0.2); h.coalescer.submit(s(.building, "b"))
        #expect(h.sent.count == 1)
        h.advance(0.5)
        #expect(h.sent.count == 1)
        h.advance(0.1)
        #expect(h.sent == [s(.thinking), s(.building, "b")])
    }
    @Test func anUpdateAfterTheIntervalIsSentAtOnce() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(1.5); h.coalescer.submit(s(.editing))
        #expect(h.sent.count == 2)
    }
    @Test func terminalPhaseIsImmediateAndCancelsPending() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(0.1); h.coalescer.submit(s(.editing))
        h.coalescer.submit(s(.done))
        #expect(h.sent == [s(.thinking), s(.done)])
        #expect(h.pendingTimers == 0)
        h.advance(5)
        #expect(h.sent.count == 2)
    }
    @Test func duplicateStateIsDropped() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(2); h.coalescer.submit(s(.thinking))
        #expect(h.sent.count == 1)
    }
    @Test func returningToTheSentStateCancelsThePendingUpdate() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.advance(0.1); h.coalescer.submit(s(.editing))
        h.advance(0.1); h.coalescer.submit(s(.thinking))
        h.advance(2)
        #expect(h.sent.count == 1)
    }

    @Test func submitsAfterATerminalPhaseAreIgnored() {
        let h = Harness()
        h.coalescer.submit(s(.thinking))
        h.coalescer.submit(s(.done))
        h.advance(5); h.coalescer.submit(s(.editing))
        h.coalescer.submit(s(.failed))
        h.advance(5)
        #expect(h.sent == [s(.thinking), s(.done)])
    }
}
