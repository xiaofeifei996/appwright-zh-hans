import Testing
import Foundation
@testable import EditRunKit

private let domain = "komga.local:25600"
private let card = NetworkApproval(domain: domain, reason: "Read your comics.", isLocal: true)

private func use(_ id: String) -> ContentBlock {
    let input = JSONValue.object(["domain": .string(domain), "reason": .string("Read your comics.")])
    return .toolUse(id: id, name: RequestNetworkAccess.name, input: input, rawInput: input.serialized())
}

private func result(_ id: String, _ text: String) -> AgentMessage {
    AgentMessage(role: .user, content: [.toolResult(toolUseID: id, text: text, isError: false)])
}

private func summary(_ index: Int, _ kinds: [AgentLogEntry.Kind]) -> AgentRequestSummary {
    AgentRequestSummary(index: index, prompt: "p\(index)", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
                        usage: TokenUsage(), costUSD: nil, filesChanged: [],
                        log: kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) },
                        startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0)
}

private func thread(first: String = RequestNetworkAccess.result(approved: true, domain: domain),
                    second: String = RequestNetworkAccess.alreadyApproved(domain: domain),
                    firstLog: [AgentLogEntry.Kind] = [.askedNetworkAccess(domain: domain), .networkAccess(domain: domain, approved: true)],
                    secondLog: [AgentLogEntry.Kind] = [.networkAccess(domain: domain, approved: true)]) -> AgentThread {
    var t = AgentThread.new(model: "claude-opus-5-5")
    t.messages = [AgentMessage(role: .user, content: [.text("p0")]), AgentMessage(role: .assistant, content: [use("n1")]),
                  result("n1", first), AgentMessage(role: .assistant, content: [.text("Done 1.")]),
                  AgentMessage(role: .user, content: [.text("p1")]), AgentMessage(role: .assistant, content: [use("n2")]),
                  result("n2", second), AgentMessage(role: .assistant, content: [.text("Done 2.")])]
    t.requests = [summary(0, firstLog), summary(1, secondLog)]
    return t
}

private func observation(card shown: NetworkApproval? = card, allowed: [String] = [domain],
                         source: String = "static let server = \"http://komga.local:25600\"",
                         allowsLocal: Bool? = true) -> AgentChatE2EVerdict.NetworkObservation {
    AgentChatE2EVerdict.NetworkObservation(expectedCard: card, shownCard: shown, allowedDomainsAfterRequest1: allowed,
                                           sourceAfterRequest1: source, guestAllowsLocalNetworking: allowsLocal)
}

private func reasons(_ network: AgentChatE2EVerdict.NetworkObservation?, thread: AgentThread? = thread()) -> [String] {
    AgentChatE2EVerdict.networkDifferences(network, persisted: thread)
}

@Suite struct AgentChatE2EVerdictNetworkTests {
    @Test func theApprovedFlowPasses() { #expect(reasons(observation()).isEmpty) }

    @Test func aRunWithoutNetworkScriptingSkipsTheChecks() { #expect(reasons(nil).isEmpty) }

    @Test func failsIfTheUserWasShownADifferentCard() {
        let other = NetworkApproval(domain: "other.com", reason: "x", isLocal: false)
        #expect(reasons(observation(card: other)).contains { $0.contains("approval card") })
        #expect(reasons(observation(card: nil)).contains { $0.contains("approval card") })
    }

    @Test func failsIfTheApprovalWasNotSavedToTheProject() {
        #expect(reasons(observation(allowed: [])).contains { $0.contains("approved list") })
    }

    @Test func failsIfTheCodeDoesNotReferenceTheDomain() {
        #expect(reasons(observation(source: "struct ContentView {}")).contains { $0.contains("reference") })
    }

    @Test func failsIfTheGuestPlistDoesNotAllowLocalNetworking() {
        #expect(reasons(observation(allowsLocal: false)).contains { $0.contains("NSAllowsLocalNetworking") })
        #expect(reasons(observation(allowsLocal: nil)).contains { $0.contains("NSAllowsLocalNetworking") })
    }

    @Test func failsIfTheFirstResultWasNotAnApproval() {
        let denied = thread(first: RequestNetworkAccess.result(approved: false, domain: domain))
        #expect(reasons(observation(), thread: denied).contains { $0.contains("first network request") })
    }

    @Test func failsIfTheRepeatedRequestWaitedAgain() {
        let again = thread(second: RequestNetworkAccess.result(approved: true, domain: domain),
                           secondLog: [.askedNetworkAccess(domain: domain), .networkAccess(domain: domain, approved: true)])
        let found = reasons(observation(), thread: again)
        #expect(found.contains { $0.contains("already approved") })
        #expect(found.contains { $0.contains("asked again") })
    }

    @Test func failsIfTheThreadHoldsTheWrongNumberOfRequests() {
        var one = thread()
        one.messages = Array(one.messages.prefix(4))
        #expect(reasons(observation(), thread: one).contains { $0.contains("network requests") })
        #expect(reasons(observation(), thread: nil).contains { $0.contains("thread.json") })
    }
}
