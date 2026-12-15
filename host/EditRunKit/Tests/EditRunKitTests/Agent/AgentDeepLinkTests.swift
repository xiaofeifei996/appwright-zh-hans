import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentDeepLinkTests {
    @Test func buildsTheAgentURL() {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        #expect(AgentDeepLink.url(projectID: id).absoluteString == "appwright://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF")
    }
    @Test func roundTrips() {
        let id = UUID()
        #expect(AgentDeepLink.projectID(from: AgentDeepLink.url(projectID: id)) == id)
    }
    @Test(arguments: [
        "appwright://other/6F9619FF-8B86-D011-B42D-00C04FC964FF",
        "appwright://agent",
        "appwright://agent/",
        "appwright://agent/not-a-uuid",
        "appwright://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF/extra",
        "https://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF",
        "otherscheme://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF",
        "appwright:///agent/6F9619FF-8B86-D011-B42D-00C04FC964FF",
    ])
    func foreignOrMalformedURLsReturnNil(raw: String) {
        #expect(AgentDeepLink.projectID(from: URL(string: raw)!) == nil)
    }
}
