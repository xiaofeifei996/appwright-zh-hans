import Foundation

/// A finished review of one request, kept with the request's summary.
public struct AgentReview: Codable, Equatable, Sendable {
    public var findings: [ReviewFinding]
    public var usage: TokenUsage
    /// Nil when the model isn't in the price table.
    public var costUSD: Double?
    public var model: String
    public var reviewedAt: Date

    public init(findings: [ReviewFinding], usage: TokenUsage, costUSD: Double?, model: String, reviewedAt: Date) {
        self.findings = findings; self.usage = usage; self.costUSD = costUSD; self.model = model; self.reviewedAt = reviewedAt
    }
}

public enum AgentReviewError: Error, Equatable, Sendable {
    /// The reviewer ran out of turns, or ended twice, without reporting.
    case incomplete
}

extension AgentReviewError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .incomplete: "The review ended without a result. Try again."
        }
    }
}
