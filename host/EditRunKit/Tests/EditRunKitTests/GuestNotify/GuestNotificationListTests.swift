import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestNotificationListTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func pending(_ id: String, title: String = "", body: String = "", in seconds: TimeInterval?,
                         repeats: Bool = false) -> PendingGuestNotification {
        PendingGuestNotification(id: id, title: title, body: body, nextFireDate: seconds.map { now.addingTimeInterval($0) },
                                 repeats: repeats)
    }

    @Test func rowsAreOrderedByNextFireDateWithUnknownDatesLast() {
        let rows = GuestNotificationList.rows([pending("c", title: "C", in: nil), pending("b", title: "B", in: 600),
                                               pending("a", title: "A", in: 60), pending("d", title: "D", in: nil)])
        #expect(rows.map(\.id) == ["a", "b", "c", "d"])
    }

    @Test func theTitleFallsBackToTheBodyAndThenTheIdentifier() {
        let rows = GuestNotificationList.rows([pending("a", title: "Drink water", body: "A glass", in: 1),
                                               pending("b", body: "Standup in 5 minutes", in: 2),
                                               pending("c", in: 3)])
        #expect(rows.map(\.title) == ["Drink water", "Standup in 5 minutes", "c"])
        #expect(rows.map(\.detail) == ["A glass", nil, nil])
    }

    @Test func repeatingNotificationsSaySo() {
        let rows = GuestNotificationList.rows([pending("a", title: "A", in: 1, repeats: true), pending("b", title: "B", in: 2)])
        #expect(rows.map(\.repeatLabel) == ["Repeats", nil])
    }

    @Test func theNextFireDateCarriesOver() {
        #expect(GuestNotificationList.rows([pending("a", title: "A", in: 90)]).first?.nextFireDate == now.addingTimeInterval(90))
    }
}
