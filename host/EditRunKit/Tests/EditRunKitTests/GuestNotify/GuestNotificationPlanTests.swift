import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestNotificationPlanTests {
    private let project = UUID()

    private func content(id: String = "a", badge: Int? = nil, sound: Bool = false,
                         trigger: GuestTriggerRequest = .interval(5, repeats: false)) -> GuestNotificationContent {
        GuestNotificationContent(id: id, title: "Title", subtitle: "Sub", body: "Body", hasSound: sound, badge: badge,
                                 trigger: trigger)
    }

    private func plan(_ content: GuestNotificationContent) -> Result<GuestNotificationPlan, GuestNotifyError> {
        GuestNotificationPlan.make(content: content, projectID: project)
    }

    @Test func identifiersRoundTripInsideTheirOwnProjectOnly() {
        let other = UUID()
        let full = GuestNotificationID.make(projectID: project, id: "water.1")
        #expect(full == "guest.\(project.uuidString).water.1")
        #expect(GuestNotificationID.guestID(full, in: project) == "water.1")
        #expect(GuestNotificationID.guestID(full, in: other) == nil)
        #expect(GuestNotificationID.guestID("agent.123", in: project) == nil)
        #expect(GuestNotificationID.projectID(of: full) == project)
        #expect(GuestNotificationID.projectID(of: "guest.nope.x") == nil)
        #expect(GuestNotificationID.isGuest(full))
        #expect(!GuestNotificationID.isGuest("studio.blackpaw.agent.1"))
    }

    @Test func intervalMustBePositiveAndRepeatsAtLeastAMinute() {
        #expect(plan(content(trigger: .interval(0, repeats: false))) == .failure(.invalidTrigger))
        #expect(plan(content(trigger: .interval(-3, repeats: false))) == .failure(.invalidTrigger))
        #expect(plan(content(trigger: .interval(59, repeats: true))) == .failure(.repeatingIntervalTooShort))
        #expect((try? plan(content(trigger: .interval(60, repeats: true))).get().trigger) == .interval(60, repeats: true))
        #expect((try? plan(content(trigger: .interval(0.5, repeats: false))).get().trigger) == .interval(0.5, repeats: false))
    }

    @Test func calendarComponentsAreRangeCheckedAndNotEmpty() throws {
        #expect(plan(content(trigger: .calendar(GuestCalendarFields(), repeats: true))) == .failure(.invalidTrigger))
        let bad: [GuestCalendarFields] = [.init(month: 13), .init(month: 0), .init(day: 32), .init(weekday: 8),
                                          .init(weekday: 0), .init(hour: 24), .init(minute: 60), .init(second: -1),
                                          .init(year: 0), .init(year: 10_000)]
        for fields in bad {
            #expect(plan(content(trigger: .calendar(fields, repeats: false))) == .failure(.invalidTrigger), "\(fields)")
        }
        let made = try plan(content(trigger: .calendar(.init(weekday: 2, hour: 9, minute: 30), repeats: true))).get()
        var expected = DateComponents()
        expected.weekday = 2; expected.hour = 9; expected.minute = 30
        #expect(made.trigger == .calendar(expected, repeats: true))
    }

    @Test func userInfoDeepLinksBackToTheProject() throws {
        let made = try plan(content()).get()
        let link = try #require(made.userInfo[GuestNotificationPlan.deepLinkKey]).flatMap(URL.init(string:))
        #expect(RunLink.projectID(from: try #require(link)) == project)
        #expect(made.userInfo[GuestNotificationPlan.guestProjectKey] == project.uuidString)
        #expect(made.identifier == GuestNotificationID.make(projectID: project, id: "a"))
    }

    @Test func badgesClampToZeroOrOne() throws {
        #expect(try plan(content(badge: nil)).get().badge == nil)
        #expect(try plan(content(badge: 0)).get().badge == 0)
        #expect(try plan(content(badge: -4)).get().badge == 0)
        #expect(try plan(content(badge: 1)).get().badge == 1)
        #expect(try plan(content(badge: 99)).get().badge == 1)
    }

    @Test func textAndSoundCarryOver() throws {
        let made = try plan(content(sound: true)).get()
        #expect(made.title == "Title" && made.subtitle == "Sub" && made.body == "Body" && made.hasSound)
    }
}
