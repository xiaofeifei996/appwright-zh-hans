import EditRunKit
import SwiftUI

/// Screenshot scenes for the agent-check banner (`-ui-demo agent-check`, `agent-check-done`, `agent-check-driving`) and the chat toast
/// (`agent-check-toast`, `agent-check-toast-problem`). They go through the same `AgentCheckTracker.perform` path as a
/// real check; only the holds are stretched so the Done banner and the toast stay up for the capture.
@MainActor
enum AgentCheckDemo {
    /// The window the banner counts down from.
    static let windowSeconds = 10
    /// How long the scenes leave the checking state up (the capture comes well before).
    static let hold: Duration = .seconds(3_600)
    /// Long enough for the chat sheet to be up before its toast arrives.
    static let toastDelay: Duration = .milliseconds(2_500)

    /// A tracker for the scene, or nil to use the app's own. Toast scenes raise their toast once the sheet is up.
    static func tracker(for scene: UIDemo.Scene) -> AgentCheckTracker? {
        guard scene.isAgentCheck || scene.isCheckToast else { return nil }
        let tracker = AgentCheckTracker(sleep: { _ in try await Task.sleep(for: hold) })
        if scene.isCheckToast {
            let report = AgentAppRunReport(outcome: scene == .agentCheckToastProblem ? .crashed : .running, ranForMs: 5_000)
            Task { @MainActor in
                try? await Task.sleep(for: toastDelay)
                _ = try? await tracker.perform(AgentAppRunRequest(seconds: 5, isFinal: false)) { report }
            }
        }
        return tracker
    }

    /// Opens the app under an agent check and holds it there (`agent-check`), or hands it over with Done
    /// (`agent-check-done`). Unstructured, like `UIDemo.driveHome`: the cover takes the Apps tab off screen, which
    /// cancels the caller's task.
    static func drive(_ scene: UIDemo.Scene, launcher: GuestLauncher, bundleId: String, projectID: UUID) async {
        (launcher.runtime as? StubGuestRuntime)?.content = { UIHostingController(rootView: DemoWeatherCard()) }
        let request = AgentAppRunRequest(seconds: windowSeconds, isFinal: true)
        Task { @MainActor in
            try? await Task.sleep(for: UIDemo.settle)
            _ = try? await launcher.agentChecks.perform(request) {
                _ = await launcher.launchInstalled(bundleId: bundleId, projectID: projectID)
                await UIDemo.waitUntil { launcher.isCoverOnScreen }
                launcher.agentChecks.watchStarted()
                if scene == .agentCheckDone {
                    try? await Task.sleep(for: .seconds(1))
                    return AgentAppRunReport(outcome: .running, ranForMs: 5_000, leftOpen: true)
                }
                if scene == .agentCheckDriving { launcher.agentChecks.stepStarted(1, of: 5) }
                try? await Task.sleep(for: hold)
                return AgentAppRunReport(outcome: .stoppedByUser)
            }
        }
    }
}

/// What the demo's guest draws: the Weather Card the demo project holds, as the built app would show it.
struct DemoWeatherCard: View {
    @State private var isCelsius = true
    private let forecast = [21, 23, 19, 24, 22]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Lisbon").font(.largeTitle.bold())
            Text(isCelsius ? "21°C" : "70°F").font(.system(size: 64, weight: .thin))
            HStack(spacing: 12) {
                ForEach(forecast.indices, id: \.self) { day in
                    VStack(spacing: 6) {
                        Image(systemName: day.isMultiple(of: 2) ? "sun.max.fill" : "cloud.sun.fill")
                            .symbolRenderingMode(.multicolor)
                        Text("\(forecast[day])°").monospacedDigit()
                    }
                }
            }
            Toggle("Celsius", isOn: $isCelsius)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
