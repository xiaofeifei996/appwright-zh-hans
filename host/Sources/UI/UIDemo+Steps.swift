import EditRunKit
import UIKit

/// Screenshot scenes for run rows that drove the app (P-11): `-ui-demo agent-chat-steps` (six steps, three pictures),
/// `agent-chat-steps-failed` (steps that went wrong, then skipped ones) and `agent-chat-run-hang` (Hang and Peak notes).
extension UIDemo {
    /// One finished request whose last run is the scene's row, written as the chat's thread.
    @MainActor
    static func seedStepsThread(_ scene: Scene, store: ProjectStore, projectID: UUID) {
        let ref = { (n: Int) in
            ScreenshotRef(run: "app-run-2", file: "demo-agent-steps/app-run-2/step-\(n).jpg", bytes: 20_000, width: 393,
                          height: 852, screen: nil)
        }
        let run: AgentLogEntry.Kind = switch scene {
        case .agentStepsFailed:
            .ranApp(outcome: .running, ranForMs: 5_000, final: false, steps: [
                AgentStepLine(step: .tap(id: 3, label: "Milk"), status: .ok),
                AgentStepLine(step: .tap(id: 7, label: "Remind me"), status: .stale),
                AgentStepLine(step: .tap(id: 40, label: "Archive"), status: .notFound),
                AgentStepLine(step: .type(id: 5, label: "Note", text: "Pick up after work", clear: false), status: .timeout),
                AgentStepLine(step: .back, status: .notRun),
                AgentStepLine(step: .shot, status: .notRun),
            ])
        case .agentRunHang:
            .ranApp(outcome: .running, ranForMs: 6_000, final: false, hangMs: 2_400, peakBytes: 180 * 1_048_576)
        default:
            .ranApp(outcome: .running, ranForMs: 5_000, final: false, screenshot: ref(1),
                    shot: ScreenshotRecord(runId: "app-run-2", bytes: 20_000, blank: false), steps: [
                        AgentStepLine(step: .tap(id: 3, label: "Milk"), status: .ok),
                        AgentStepLine(step: .tap(id: 6, label: "Done"), status: .ok),
                        AgentStepLine(step: .shot, status: .ok),
                        AgentStepLine(step: .back, status: .ok),
                        AgentStepLine(step: .type(id: 9, label: "New item", text: "Juice", clear: true), status: .ok),
                        AgentStepLine(step: .scroll(id: nil, label: nil, direction: .down), status: .ok),
                    ], extraScreenshots: [ref(2), ref(3)])
        }
        // Just the run, so its row is on screen even at the largest text size.
        let log: [AgentLogEntry.Kind] = [
            .turnUsage(turn: 1, usage: TokenUsage(input: 2_400, output: 300, cacheRead: 9_860), costUSD: 0.02),
            .toolCall(name: "run", target: nil), run,
        ]
        var thread = AgentThread.new(model: DemoModelID.sonnet).appendingUserText(Self.stepsPrompt)
        let first = thread.messages.count - 1
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("Done.")]))
        thread.requests.append(AgentRequestSummary(
            index: 0, prompt: Self.stepsPrompt, firstMessageIndex: first, outcome: "succeeded", outcomeDetail: nil,
            usage: TokenUsage(input: 6_200, output: 3_100, cacheRead: 18_400), costUSD: 0.11,
            filesChanged: ["ContentView.swift"], log: log.enumerated().map { AgentLogEntry(id: $0, kind: $1) },
            startedAt: Date().addingTimeInterval(-600), wallTimeSeconds: 71))
        thread.contextTokens = 24_600
        try? AgentChat.write(thread, to: AgentChat.threadURL(store: store, projectID: projectID))
        if scene == .agentSteps { (1...3).forEach { Self.seedStepPicture(ref($0), step: $0) } }
    }

    private static let stepsPrompt = "Let me tick items off and add new ones"

    /// A generated phone screen per picture, each a little different so the thumbnails read as separate moments.
    private static func seedStepPicture(_ ref: ScreenshotRef, step: Int) {
        let url = runsRoot.appendingPathComponent(ref.file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: ref.width, height: ref.height)
        let titles = ["Groceries", "Milk", "Groceries"]
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemGroupedBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            NSAttributedString(string: titles[step - 1], attributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: UIColor.label]).draw(at: CGPoint(x: 20, y: 70))
            UIColor.secondarySystemGroupedBackground.setFill()
            let rows = step == 2 ? 2 : 5
            for row in 0..<rows {
                UIBezierPath(roundedRect: CGRect(x: 16, y: 140 + row * 56, width: 361, height: 48), cornerRadius: 10).fill()
            }
            if step == 2 {
                UIColor.systemGreen.setFill()
                UIBezierPath(roundedRect: CGRect(x: 300, y: 150, width: 60, height: 28), cornerRadius: 14).fill()
            }
        }
        try? image.jpegData(compressionQuality: 0.85)?.write(to: url, options: .atomic)
    }
}
