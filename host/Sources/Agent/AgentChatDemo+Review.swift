import EditRunKit
import Foundation

extension AgentChatDemo {
    static let reviewPrompt = "Make the high temperature stand out"

    /// A finished build request with a saved review, as `-ui-demo agent-chat-review-findings` / `-review-clean` show it.
    /// The request's start and end states are saved too, so the card offers Review again and Fix these.
    @MainActor
    static func seedReview(store: ProjectStore, projectID: UUID, clean: Bool, now: Date = Date()) {
        var thread = AgentThread.new(model: DemoModelID.sonnet).appendingUserText(reviewPrompt)
        thread.messages.append(AgentMessage(role: .assistant, content: [.text(builtReply)]))
        let usage = TokenUsage(input: 2_400, output: 420, cacheRead: 9_860)
        let kinds: [AgentLogEntry.Kind] = [.turnUsage(turn: 1, usage: usage, costUSD: 0.02),
                                           .fileWritten(name: "ContentView.swift", bytes: 1_240, linesAdded: 6, linesRemoved: 2),
                                           .build(succeeded: true, errorCount: 0, errors: nil),
                                           .turnUsage(turn: 2, usage: usage, costUSD: 0.02)]
        let findings: [ReviewFinding] = clean ? [] : [
            ReviewFinding(severity: .high, file: "ContentView.swift", line: 42,
                          problem: "The forecast array is indexed with 0 before it has loaded, so the card crashes on a slow connection.",
                          fix: "Use forecast.first and show a placeholder while it is nil."),
            ReviewFinding(severity: .medium, file: "ContentView.swift", line: 57,
                          problem: "The high temperature uses a fixed 34 pt font, so it ignores the user's text size.",
                          fix: "Use .largeTitle.bold() instead of a fixed size."),
            ReviewFinding(severity: .low, file: "WeatherCard.swift", line: nil,
                          problem: "The temperature icon has no accessibility label.",
                          fix: "Add .accessibilityLabel(\"High temperature\")."),
        ]
        let review = AgentReview(findings: findings, usage: TokenUsage(input: 6_200, output: 480), costUSD: 0.03,
                                 model: DemoModelID.sonnet, reviewedAt: now.addingTimeInterval(-30))
        let snapshots = AgentSnapshotStore(store: store, projectID: projectID)
        let snapshotID = try? snapshots.take(n: 0, kind: .agent, label: reviewPrompt)
        if let snapshotID { try? snapshots.recordEnd(id: snapshotID) }
        thread.requests.append(AgentRequestSummary(
            index: 0, prompt: reviewPrompt, firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
            usage: usage, costUSD: 0.04, filesChanged: ["ContentView.swift"],
            log: kinds.enumerated().map { AgentLogEntry(id: $0, kind: $1) }, startedAt: now.addingTimeInterval(-120),
            wallTimeSeconds: 21, snapshotID: snapshotID, review: review))
        thread.contextTokens = 12_680
        thread.nextSnapshot = 1
        try? AgentChat.write(thread, to: AgentChat.threadURL(store: store, projectID: projectID))
    }
}
