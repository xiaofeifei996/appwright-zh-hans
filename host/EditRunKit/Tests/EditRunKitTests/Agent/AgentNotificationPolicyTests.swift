import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentNotificationPolicyTests {
    private let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    private var policy: AgentNotificationPolicy { .init(projectID: id, projectName: "Notes") }

    @Test(arguments: [
        (AgentNotificationEvent.progress, false), (.stopped, false), (.cancelled, false),
        (.question(count: 2), true), (.readyToTest, true), (.done(summary: "Added dark mode"), true),
        (.failed(reason: "Out of turns"), true),
    ])
    func firesOnlyForUserFacingEventsWhenBackgrounded(event: AgentNotificationEvent, fires: Bool) {
        #expect((policy.decide(event, appIsForeground: false) != nil) == fires)
    }

    @Test(arguments: [
        AgentNotificationEvent.progress, .stopped, .cancelled, .question(count: 1), .readyToTest,
        .done(summary: "x"), .failed(reason: "y"),
    ])
    func nothingFiresInTheForeground(event: AgentNotificationEvent) {
        #expect(policy.decide(event, appIsForeground: true) == nil)
    }

    @Test func payloadCarriesThreadIDAndDeepLink() throws {
        let n = try #require(policy.decide(.done(summary: "Added dark mode"), appIsForeground: false))
        #expect(n.threadID == id.uuidString)
        #expect(n.deepLink == AgentDeepLink.url(projectID: id))
        #expect(n.title == "Notes")
        #expect(n.body == "Added dark mode")
    }

    @Test func textPerEvent() throws {
        #expect(try #require(policy.decide(.question(count: 1), appIsForeground: false)).body == "1 question needs your answer")
        #expect(try #require(policy.decide(.question(count: 3), appIsForeground: false)).body == "3 questions need your answer")
        #expect(try #require(policy.decide(.networkApproval(domain: "komga.local:25600"), appIsForeground: false)).body
                == "Allow network access to komga.local:25600?")
        #expect(policy.decide(.networkApproval(domain: "a.com"), appIsForeground: true) == nil)
        #expect(try #require(policy.decide(.readyToTest, appIsForeground: false)).body == "Ready for you to test")
        #expect(try #require(policy.decide(.failed(reason: "Out of turns"), appIsForeground: false)).body == "Out of turns")
    }

    @Test func summaryUsesItsFirstLineTruncated() throws {
        let long = "First line " + String(repeating: "x", count: 300) + "\nsecond"
        let body = try #require(policy.decide(.done(summary: long), appIsForeground: false)).body
        #expect(body.count <= AgentNotificationPolicy.maxBodyLength)
        #expect(!body.contains("\n"))
        #expect(try #require(policy.decide(.done(summary: "  \n"), appIsForeground: false)).body == "Finished")
    }
}
