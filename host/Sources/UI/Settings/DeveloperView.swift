import EditRunKit
import SwiftUI

/// Settings › Developer: build, eval and spike tools for the developer and device testers. Always shown in debug
/// builds; release builds show it once the version row has been tapped seven times.
struct DeveloperView: View {
    let env: EditorEnvironment
    @State private var presentations = DeveloperPresentations()
    @Environment(\.popSettingsToRoot) private var popToRoot

    var body: some View {
        Form {
            Section {
                Button("Share All Runs", systemImage: "square.and.arrow.up") { presentations.shareRuns(documents: env.documents) }
                NavigationLink(value: SettingsDestination.buildStatus) {
                    Label("Build Status", systemImage: "gauge.with.dots.needle.50percent")
                }
                NavigationLink { AgentEvalView(env: env) } label: { Label("Run Eval", systemImage: "checklist") }
                    .disabled(!env.agentSettings.hasKey)
                Button("Lab", systemImage: "flask") { presentations.isShowingLab = true }
                NavigationLink { BackgroundSpikeView(env: env) } label: { Label("Background Spike", systemImage: "moon.zzz") }
                NavigationLink { FrameworkProbeView(env: env) } label: { Label("Framework Probe", systemImage: "shippingbox") }
            } footer: {
                Text(footer)
            }
            if !env.developerTools.isAlwaysVisible {
                Section {
                    Button("Hide Developer Tools") {
                        env.developerTools.lock()
                        popToRoot()
                    }
                }
            }
        }
        .settingsAccessibilityLayout()
        .developerPresentations(presentations)
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let tool = env.scenario?.opensDeveloperTool else { return }
            try? await Task.sleep(for: .seconds(1))  // after the push settles, as a tap on the row would be
            presentations.open(tool, documents: env.documents)
        }
    }

    private var footer: String {
        let eval = env.agentSettings.hasKey ? "" : " Run Eval needs an API key."
        return "Share All Runs exports the agent's run logs for a bug report. The eval spends API credits.\(eval)"
    }
}
