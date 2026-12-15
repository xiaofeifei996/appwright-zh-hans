import Foundation

/// What a chat has cost so far, for the header: the known part, and whether anything was left out of it.
///
/// It sums every finished request, every review (including ones a later Review run replaced) and the request in flight.
/// An item with no cost (no prices for its model, a missing usage chunk) adds nothing and makes the total partial.
public struct ChatCostTotal: Equatable, Sendable {
    /// The in-flight request's cost, as the runner knows it so far.
    public struct Live: Equatable, Sendable {
        public var knownUSD: Double
        public var isUnknown: Bool
        public init(knownUSD: Double, isUnknown: Bool) { self.knownUSD = knownUSD; self.isUnknown = isUnknown }
    }

    public let knownUSD: Double
    /// True when some request or review has no known cost, so `knownUSD` is a floor.
    public let isPartial: Bool

    public init(thread: AgentThread?, live: Live? = nil) {
        var known = 0.0
        var partial = false
        func add(_ cost: Double?) { if let cost { known += cost } else { partial = true } }
        for request in thread?.requests ?? [] {
            add(request.costUSD)
            if let review = request.review { add(review.costUSD) }
            known += request.replacedReviewCostUSD ?? 0
            if request.replacedReviewCostUnknown == true { partial = true }
        }
        if let live {
            known += live.knownUSD
            if live.isUnknown { partial = true }
        } else if let pending = thread?.pendingRequest {
            // After a relaunch, a request waiting on the user has no runner; its saved counters stand in for it.
            known += pending.progress.knownCostUSD
            if pending.progress.hasUnpricedTurn { partial = true }
        } else if let open = thread?.openRequest, open.index >= (thread?.requests.count ?? 0) {
            // An interrupted request: the cost saved at its last checkpoint, and whatever it spent after that is lost.
            known += (open.knownCostUSD ?? 0) + (open.replacedReviewCostUSD ?? 0)
            partial = true
        }
        knownUSD = known
        isPartial = partial
    }

    /// Below this a total shows as "<$0.01".
    private static let oneCent = 0.01

    /// "$0.42", "<$0.01", "≥ $0.42"; nil when there is nothing known to show.
    public var subtitlePart: String? {
        guard knownUSD > 0 else { return nil }
        let amount = Pricing.format(max(knownUSD, Self.oneCent))
        if isPartial { return "≥ \(amount)" }
        return knownUSD < Self.oneCent ? "<$0.01" : amount
    }

    /// For VoiceOver: "Cost so far: 42 cents", "…: at least 42 cents"; nil when there is nothing known to say.
    public var spokenCost: String? {
        guard knownUSD > 0 else { return nil }
        let cents = Int((knownUSD * 100).rounded())
        let amount: String
        if knownUSD < Self.oneCent {
            amount = isPartial ? "1 cent" : "under 1 cent"
        } else {
            let (dollars, rest) = cents.quotientAndRemainder(dividingBy: 100)
            let parts = [dollars > 0 ? "\(dollars) dollar\(dollars == 1 ? "" : "s")" : nil,
                         rest > 0 || dollars == 0 ? "\(rest) cent\(rest == 1 ? "" : "s")" : nil]
            amount = parts.compactMap { $0 }.joined(separator: " ")
        }
        return "Cost so far: \(isPartial ? "at least " : "")\(amount)"
    }
}

extension AgentRequestSummary {
    /// Saves `next` as the request's review. The one it replaces stays in the chat's cost.
    mutating func replaceReview(with next: AgentReview) {
        if let old = review {
            if let cost = old.costUSD { replacedReviewCostUSD = (replacedReviewCostUSD ?? 0) + cost } else { replacedReviewCostUnknown = true }
        }
        review = next
    }
}

extension AgentRequestSummary {
    /// The review cost of a summary that is about to be dropped (Retry): its own review and the reviews that one replaced.
    var reviewCostCarriedOn: (usd: Double?, isUnknown: Bool) {
        let own = review?.costUSD ?? 0
        let total = own + (replacedReviewCostUSD ?? 0)
        return (total > 0 ? total : nil, (review != nil && review?.costUSD == nil) || replacedReviewCostUnknown == true)
    }
}
