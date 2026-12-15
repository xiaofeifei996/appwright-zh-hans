import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestNotificationPresentationTests {
    @Test func aGuestNotificationShowsAsABannerInTheForeground() throws {
        let plan = try GuestNotificationPlan.make(
            content: GuestNotificationContent(id: "a", title: "t", subtitle: "", body: "", hasSound: true, badge: nil,
                                              trigger: .interval(5, repeats: false)),
            projectID: UUID()).get()
        let userInfo: [AnyHashable: Any] = plan.userInfo
        #expect(GuestNotificationPresentation.foreground(userInfo: userInfo) == [.banner, .list, .sound])
    }

    @Test func appwrightsOwnNotificationsStayHiddenInTheForeground() {
        #expect(GuestNotificationPresentation.foreground(userInfo: ["deepLink": "appwright://agent/x"]).isEmpty)
        #expect(GuestNotificationPresentation.foreground(userInfo: [:]).isEmpty)
    }

    @Test func aMalformedGuestMarkerIsNotAGuestNotification() {
        #expect(GuestNotificationPresentation.foreground(userInfo: ["guestProject": 42]).isEmpty)
        #expect(GuestNotificationPresentation.foreground(userInfo: ["guestProject": "not-a-uuid"]).isEmpty)
    }
}
