import Testing
import Foundation
@testable import EditRunKit

private func request(_ index: Int = 0, cost: Double?, review: Double?? = nil, replaced: Double? = nil,
                     replacedUnknown: Bool? = nil) -> AgentRequestSummary {
    var summary = AgentRequestSummary(index: index, prompt: "p", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
                                      usage: TokenUsage(), costUSD: cost, filesChanged: [], log: [],
                                      startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0)
    if let review {
        summary.review = AgentReview(findings: [], usage: TokenUsage(), costUSD: review, model: "m", reviewedAt: Date(timeIntervalSince1970: 0))
    }
    summary.replacedReviewCostUSD = replaced
    summary.replacedReviewCostUnknown = replacedUnknown
    return summary
}
private func thread(_ requests: [AgentRequestSummary]) -> AgentThread {
    AgentThread(model: "claude-opus-5-5", requests: requests)
}

@Suite struct ChatCostTotalTests {
    // MARK: Sum

    @Test func sumsFinishedRequestsAndTheirReviews() {
        let total = ChatCostTotal(thread: thread([request(0, cost: 0.10, review: 0.02), request(1, cost: 0.30)]))
        #expect(abs(total.knownUSD - 0.42) < 1e-12 && !total.isPartial)
    }

    @Test func aReplacedReviewStillCounts() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.10, review: 0.02, replaced: 0.05)]))
        #expect(abs(total.knownUSD - 0.17) < 1e-12 && !total.isPartial)
    }

    @Test func aReplacedReviewWithUnknownCostMakesItPartial() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.10, review: 0.02, replacedUnknown: true)]))
        #expect(abs(total.knownUSD - 0.12) < 1e-12 && total.isPartial)
    }

    @Test func liveProgressIsAddedToTheStoredTotal() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.10)]), live: .init(knownUSD: 0.05, isUnknown: false))
        #expect(abs(total.knownUSD - 0.15) < 1e-12 && !total.isPartial)
    }

    @Test func anUnpricedRequestAddsNothingButMarksTheTotalPartial() {
        let total = ChatCostTotal(thread: thread([request(0, cost: 0.10), request(1, cost: nil)]))
        #expect(abs(total.knownUSD - 0.10) < 1e-12 && total.isPartial)
    }

    @Test func anUnpricedLiveRequestKeepsItsKnownCostAndMarksTheTotalPartial() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.10)]), live: .init(knownUSD: 0.02, isUnknown: true))
        #expect(abs(total.knownUSD - 0.12) < 1e-12 && total.isPartial)
    }

    @Test func anUnpricedReviewMakesItPartial() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.10, review: .some(nil))]))
        #expect(abs(total.knownUSD - 0.10) < 1e-12 && total.isPartial)
    }

    // MARK: Subtitle (the spec's display table)

    @Test func noRequestsYetOmitsTheCost() {
        #expect(ChatCostTotal(thread: thread([])).subtitlePart == nil)
    }

    @Test func nothingKnownAndSomethingUnknownOmitsTheCost() {
        #expect(ChatCostTotal(thread: thread([request(cost: nil)])).subtitlePart == nil)
    }

    @Test func underACentWithNoUnknownShowsLessThanACent() {
        #expect(ChatCostTotal(thread: thread([request(cost: 0.004)])).subtitlePart == "<$0.01")
    }

    @Test func aCentOrMoreShowsTwoDecimals() {
        #expect(ChatCostTotal(thread: thread([request(cost: 0.42)])).subtitlePart == "$0.42")
        #expect(ChatCostTotal(thread: thread([request(cost: 3)])).subtitlePart == "$3.00")
    }

    @Test func aPartialSumShowsAtLeast() {
        #expect(ChatCostTotal(thread: thread([request(0, cost: 0.42), request(1, cost: nil)])).subtitlePart == "≥ $0.42")
    }

    @Test func aPartialSumUnderACentShowsAtLeastACent() {
        #expect(ChatCostTotal(thread: thread([request(0, cost: 0.003), request(1, cost: nil)])).subtitlePart == "≥ $0.01")
    }

    // MARK: VoiceOver

    @Test func spokenCostIsInCentsOrDollars() {
        #expect(ChatCostTotal(thread: thread([request(cost: 0.42)])).spokenCost == "Cost so far: 42 cents")
        #expect(ChatCostTotal(thread: thread([request(cost: 1.5)])).spokenCost == "Cost so far: 1 dollar 50 cents")
        #expect(ChatCostTotal(thread: thread([request(cost: 0.004)])).spokenCost == "Cost so far: under 1 cent")
        #expect(ChatCostTotal(thread: thread([request(0, cost: 0.42), request(1, cost: nil)])).spokenCost
                == "Cost so far: at least 42 cents")
        #expect(ChatCostTotal(thread: thread([])).spokenCost == nil)
    }

    // MARK: Header

    @Test func theHeaderSubtitleAppendsTheCostAfterTheTokens() {
        let total = ChatCostTotal(thread: thread([request(cost: 0.42)]))
        #expect(AgentChatPresentation.headerSubtitle(model: "claude-opus-5-5", contextTokens: 48_000, cost: total)
                == "Opus 5.5 · 48k tokens · $0.42")
        #expect(AgentChatPresentation.headerSubtitle(model: "claude-opus-5-5", contextTokens: 0, cost: total)
                == "Opus 5.5 · $0.42")
    }
}

@Suite struct ChatCostPersistenceTests {
    @Test func aThreadSavedBeforeTheNewFieldsDecodesWithThemNil() throws {
        let data = try AgentThreadCodec.encode(thread([request(cost: 0.1, review: 0.02)]))
        var text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("replacedReviewCost"))
        text = text.replacingOccurrences(of: "\"review\"", with: "\"review\"")
        let decoded = try AgentThreadCodec.decode(data)
        #expect(decoded.requests[0].replacedReviewCostUSD == nil && decoded.requests[0].replacedReviewCostUnknown == nil)
    }

    @Test func replacedReviewCostsRoundTrip() throws {
        let original = thread([request(cost: 0.1, review: 0.02, replaced: 0.05, replacedUnknown: true)])
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(original)) == original)
    }

    @Test func replacingAReviewBanksTheOldOnesCost() {
        var summary = request(cost: 0.1, review: 0.02, replaced: 0.05)
        let next = AgentReview(findings: [], usage: TokenUsage(), costUSD: 0.03, model: "m", reviewedAt: Date(timeIntervalSince1970: 1))
        summary.replaceReview(with: next)
        #expect(summary.review == next && abs((summary.replacedReviewCostUSD ?? 0) - 0.07) < 1e-12
                && summary.replacedReviewCostUnknown == nil)
    }

    @Test func replacingAnUnpricedReviewMarksTheCostUnknown() {
        var summary = request(cost: 0.1, review: .some(nil))
        let next = AgentReview(findings: [], usage: TokenUsage(), costUSD: 0.03, model: "m", reviewedAt: Date(timeIntervalSince1970: 1))
        summary.replaceReview(with: next)
        #expect(summary.replacedReviewCostUnknown == true)
    }

    @Test func theFirstReviewBanksNothing() {
        var summary = request(cost: 0.1)
        summary.replaceReview(with: AgentReview(findings: [], usage: TokenUsage(), costUSD: 0.03, model: "m", reviewedAt: Date(timeIntervalSince1970: 1)))
        #expect(summary.replacedReviewCostUSD == nil && summary.replacedReviewCostUnknown == nil)
    }
}

@Suite struct InterruptedRequestCostTests {
    private func abandoned(_ open: AgentOpenRequest) -> AgentRequestSummary {
        var t = AgentThread(model: "claude-opus-5-5", messages: [
            AgentMessage(role: .user, content: [.text("p")]), AgentMessage(role: .assistant, content: [.text("partial")]),
        ])
        t.openRequest = open
        return t.abandoning(open).requests[0]
    }

    @Test func anInterruptedRequestKeepsTheCostItHadSaved() {
        let open = AgentOpenRequest(index: 0, prompt: "p", firstMessageIndex: 0, startedAt: Date(timeIntervalSince1970: 0),
                                    knownCostUSD: 0.12, hasUnpricedTurn: false)
        #expect(abandoned(open).costUSD == 0.12)
    }

    @Test func anInterruptedRequestWithAnUnpricedTurnHasNoCost() {
        let open = AgentOpenRequest(index: 0, prompt: "p", firstMessageIndex: 0, startedAt: Date(timeIntervalSince1970: 0),
                                    knownCostUSD: 0.12, hasUnpricedTurn: true)
        #expect(abandoned(open).costUSD == nil)
    }

    @Test func anInterruptedRequestWithNothingSavedHasNoCost() {
        let open = AgentOpenRequest(index: 0, prompt: "p", firstMessageIndex: 0, startedAt: Date(timeIntervalSince1970: 0))
        #expect(abandoned(open).costUSD == nil)
    }

    @Test func anOpenRequestSavedBeforeTheCostFieldsDecodes() throws {
        let json = #"{"index":0,"prompt":"p","firstMessageIndex":0,"startedAt":0}"#
        let open = try JSONDecoder().decode(AgentOpenRequest.self, from: Data(json.utf8))
        #expect(open.knownCostUSD == nil && open.hasUnpricedTurn == nil)
    }
}
