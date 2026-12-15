import EditRunKit
import Foundation
import UIKit

/// The scripts behind the `agent-eval-*` scenes: scripted backends (never the network) and a stub app runner whose
/// launches cycle through running, crashed and hung, so the eval screen shows every badge. Runs go in order, so the
/// n-th backend and the n-th runner belong to the n-th run.
@MainActor
final class AgentEvalDemo {
    enum Launch { case running, crashed, hung, launchFailed }

    /// How each run's app launches, in run order; the list repeats.
    static let launches: [Launch] = [.running, .crashed, .hung, .running, .running, .launchFailed]
    /// In `agent-eval-running`, this run (0-based) never finishes: the screen is captured mid-eval.
    static let hangingRun = 3

    private let scene: UIDemo.Scene
    private var backendCalls = 0
    private var runnerCalls = 0

    init(scene: UIDemo.Scene) { self.scene = scene }

    func backend(promptIndex: Int) -> any AgentBackend {
        defer { backendCalls += 1 }
        let steps: [ScriptedBackend.Step]
        if scene == .agentEvalRunning, backendCalls == Self.hangingRun {
            steps = AgentDemo.steps(.running)
        } else if scene == .agentEvalCapped {
            steps = AgentDemo.firstTimeSteps(heavy: true)
        } else {
            steps = promptIndex == 0 ? AgentDemo.firstTimeSteps() : AgentDemo.steps(.success)
        }
        return AgentDemo.paced(steps + [Self.closing])
    }

    /// One more "Done." than any script needs: a crashed final check sends the agent back for a last word.
    private static let closing = ScriptedBackend.Step.turn(
        AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(input: 200, output: 20),
                  servedModel: AgentDemo.servedModel))

    func appRunner(runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler {
        let launch = Self.launches[runnerCalls % Self.launches.count]
        runnerCalls += 1
        return { request in
            switch launch {
            case .crashed:
                return AgentAppRunReport(
                    outcome: .crashed, ranForMs: 420,
                    crash: GuestCrashSummary(kind: .signal, signal: 5, name: "SIGTRAP",
                                             reason: "Fatal error: Unexpectedly found nil while unwrapping an Optional value",
                                             frames: []))
            case .launchFailed:
                return AgentAppRunReport(outcome: .launchFailed, detail: "The app exited before it finished launching.")
            case .running, .hung:
                var report = AgentAppRunReport(outcome: .running, ranForMs: 5_000)
                if request.screenshot, let folder = runFolder() {
                    report.shot = Self.writeShot(in: folder, run: request.isFinal ? 1 : 2)
                }
                if launch == .hung { report.diagnostics = GuestDiagnostics(hangs: [GuestHang(ms: 3_200)]) }
                return report
            }
        }
    }

    /// A generated phone screen stored the way the real runner stores a capture: `<run folder>/app-run-N/shot.jpg`.
    private static func writeShot(in folder: URL, run: Int) -> CapturedShot? {
        let name = "app-run-\(run)"
        let url = folder.appendingPathComponent(name).appendingPathComponent("shot.jpg")
        let size = CGSize(width: 393, height: 852)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(roundedRect: CGRect(x: 24, y: 140, width: 345, height: 220), cornerRadius: 24).fill()
            NSAttributedString(string: "Counter", attributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: UIColor.label])
                .draw(at: CGPoint(x: 24, y: 70))
        }
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return nil }
        return CapturedShot(run: name, file: "\(folder.lastPathComponent)/\(name)/shot.jpg", bytes: data.count,
                            width: Int(size.width), height: Int(size.height), blank: false, tree: nil)
    }
}
