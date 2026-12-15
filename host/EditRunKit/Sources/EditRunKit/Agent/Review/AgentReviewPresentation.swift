import Foundation

/// What a request card's review button shows.
public enum AgentReviewButtonState: Equatable, Sendable {
    case hidden, review, reviewAgain
    /// This request is being reviewed now.
    case running

    /// `hasEnd` says the request's end state was saved, which only happens for a request that changed the project, so it
    /// also covers "changed nothing". `isLocked` is true while anything else runs, asks or waits for the user.
    public static func state(request: AgentRequestSummary, hasEnd: Bool, isLocked: Bool, reviewingIndex: Int?) -> Self {
        guard request.outcome != "answered", request.snapshotID != nil, hasEnd else { return .hidden }
        if reviewingIndex == request.index { return .running }
        guard !isLocked else { return .hidden }
        return request.review == nil ? .review : .reviewAgain
    }
}

/// The request the Fix these button sends: the findings the user left selected, as one ordinary message to the agent.
public enum AgentReviewFixPrompt {
    /// `selected` are positions in `findings`. Nil when nothing is selected.
    public static func make(requestNumber: Int, findings: [ReviewFinding], selected: Set<Int>) -> String? {
        let chosen = findings.enumerated().filter { selected.contains($0.offset) }.map(\.element)
        guard !chosen.isEmpty else { return nil }
        let lines = chosen.enumerated().map { number, finding in
            let place = finding.line.map { "\(finding.file):\($0)" } ?? finding.file
            return "\(number + 1). [\(finding.severity.rawValue)] \(place) — \(finding.problem) Fix: \(finding.fix)"
        }
        return "A review of Request \(requestNumber) found these problems. Fix them, build, and check the result:\n\n"
            + lines.joined(separator: "\n")
    }
}
