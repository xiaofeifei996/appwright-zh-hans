import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite struct AgentDeepLinkRouterTests {
    private let id = UUID()

    @Test func anAgentLinkIsHandledAndNavigates() {
        let router = AgentDeepLinkRouter()
        #expect(router.handle(AgentDeepLink.url(projectID: id)))
        #expect(router.request?.projectID == id)
        #expect(router.request?.navigates == true)
    }
    @Test func otherLinksFallThrough() {
        let router = AgentDeepLinkRouter()
        #expect(!router.handle(URL(string: "appwright://certificate?cert=x")!))
        #expect(router.request == nil)
    }
    @Test func openingFromTheAccessoryIsAFreshRequestEachTimeAndSurvivesAWithdraw() {
        let router = AgentDeepLinkRouter()
        router.open(projectID: id)
        let first = router.request!
        #expect(first.navigates)
        router.consume(first)
        router.open(projectID: id)
        #expect(router.request != nil && router.request != first)
        router.withdrawSheetRequest(for: id)
        #expect(router.request != nil)
    }
    @Test func aWaitingRunAsksForTheSheetWithoutNavigating() {
        let router = AgentDeepLinkRouter()
        router.requestSheet(for: id)
        #expect(router.request?.navigates == false)
    }
    @Test func aNewerRequestIsNotConsumedByTheOlderOnesHandler() {
        let router = AgentDeepLinkRouter()
        router.requestSheet(for: id)
        let old = router.request!
        router.requestSheet(for: id)
        router.consume(old)
        #expect(router.request != nil)
        router.consume(router.request!)
        #expect(router.request == nil)
    }
    @Test func withdrawingDropsOnlyThatProjectsSystemRequest() {
        let router = AgentDeepLinkRouter()
        router.requestSheet(for: id)
        router.withdrawSheetRequest(for: UUID())
        #expect(router.request != nil)
        router.withdrawSheetRequest(for: id)
        #expect(router.request == nil)
    }
    @Test func withdrawingNeverDropsAUserTap() {
        let router = AgentDeepLinkRouter()
        router.handle(AgentDeepLink.url(projectID: id))
        router.withdrawSheetRequest(for: id)
        #expect(router.request != nil)
    }
}
