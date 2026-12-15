import Foundation

/// Runs one review: a fresh conversation (no chat history, no agent reasoning) that reads the request's diff, may look
/// at the code with read-only tools, and ends by calling `report_findings`. A small loop of its own, not `AgentRunner`:
/// that one is built around editing and building, and treats a text-only end as an unfinished request.
public struct AgentReviewer: Sendable {
    public static let maxTurns = 6
    static let nudge = "Call report_findings now with your findings (an empty array if there are no real problems)."
    static let lastTurnHint = "You are almost out of turns: call report_findings now."

    public static let system = """
    You are a code reviewer for a small SwiftUI iPhone app that was just changed by an AI agent. Another engineer will \
    judge the change by whether it works for the person using the app.

    You get what the user asked for and a diff of what changed, plus the full text of the changed Swift files. You \
    have read-only tools (list_files, read_file, grep_files) to look at the rest of the project.

    Find real bugs a user would hit: crashes, wrong behavior, a feature that doesn't do what was asked, broken or \
    clipped layout, missing accessibility (labels, Dynamic Type), and data loss. Ignore style, naming, formatting and \
    taste. Don't report what you can't point to in the code; read the file before you claim something is missing.

    Report at most \(ReviewFindings.maxFindings) findings, most serious first, each with the file, the line, one \
    sentence on what goes wrong and one sentence on the fix. When you find nothing real, report none. Finish by \
    calling report_findings exactly once; an empty findings array means "No problems found".
    """

    private let backend: any AgentBackend
    private let clock: @Sendable () -> Date

    public init(backend: any AgentBackend, clock: @escaping @Sendable () -> Date = Date.init) {
        self.backend = backend; self.clock = clock
    }

    /// `input` is the single user message (see `AgentReviewInput`); `sources` is what the tools read. Throws
    /// `CancellationError` when cancelled, `AgentReviewError.incomplete` when no report came, or the backend's error.
    /// `onCost` hears the cost so far after each turn, for the chat header's running total.
    public func run(input: String, sources: AgentSnapshotStore.Sources, model: AgentModel,
                    onCost: @MainActor @Sendable (ChatCostTotal.Live) -> Void = { _ in }) async throws -> AgentReview {
        let executor = ReviewToolExecutor(sources: sources)
        var messages = [AgentMessage(role: .user, content: [.text(input)])]
        var usage = TokenUsage()
        var knownCost = 0.0, hasUnpricedTurn = false
        var hasNudged = false

        for turnNumber in 1...Self.maxTurns {
            try Task.checkCancellation()
            let turn: AgentTurn
            do {
                turn = try await backend.turn(system: Self.system, messages: messages, tools: ReviewTools.specs, onDelta: { _ in })
            } catch AgentError.cancelled { throw CancellationError() }
            usage = usage + turn.usage
            if let cost = PriceBook.cost(of: turn, chat: model) { knownCost += cost } else { hasUnpricedTurn = true }
            await onCost(.init(knownUSD: knownCost, isUnknown: hasUnpricedTurn))
            messages.append(AgentMessage(role: .assistant, content: turn.content))

            let calls = turn.content.compactMap { block -> (id: String, name: String, input: JSONValue?)? in
                if case .toolUse(let id, let name, let input, _) = block { (id, name, input) } else { nil }
            }
            var results: [ContentBlock] = []
            for call in calls {
                if call.name == ReviewFindings.toolName {
                    switch ReviewFindings.parse(call.input) {
                    case .success(let findings):
                        return AgentReview(findings: findings, usage: usage, costUSD: hasUnpricedTurn ? nil : knownCost,
                                           model: model.id, reviewedAt: clock())
                    case .failure(let error):
                        results.append(.toolResult(toolUseID: call.id, text: error.message, isError: true))
                    }
                } else {
                    let outcome = executor.execute(name: call.name, input: call.input)
                    results.append(.toolResult(toolUseID: call.id, text: outcome.text, isError: outcome.isError))
                }
            }

            guard turnNumber < Self.maxTurns else { break }
            if calls.isEmpty {
                // Text only: one reminder, then give up.
                guard !hasNudged else { break }
                hasNudged = true
                results = [.text(Self.nudge)]
            } else if turnNumber == Self.maxTurns - 1 {
                results.append(.text(Self.lastTurnHint))
            }
            messages.append(AgentMessage(role: .user, content: results))
        }
        throw AgentReviewError.incomplete
    }
}
