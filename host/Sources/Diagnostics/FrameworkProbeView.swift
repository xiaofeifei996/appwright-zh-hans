import EditRunKit
import SwiftUI

/// Settings › Developer › Framework Probe. Builds and runs the probe guest, then shows what each permission did.
struct FrameworkProbeView: View {
    let env: EditorEnvironment
    @State private var runner: FrameworkProbeRunner?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            if let runner { content(runner) }
        }
        .navigationTitle("Framework Probe")
        .task { if runner == nil { runner = FrameworkProbeRunner(env: env) } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, runner?.phase == .running { runner?.collect() }
        }
    }

    @ViewBuilder
    private func content(_ runner: FrameworkProbeRunner) -> some View {
        Section {
            Button("Build and run the probe") { runner.start() }.disabled(runner.isBusy)
            Button("Collect results") { runner.collect() }.disabled(runner.phase != .running && runner.phase != .finished)
        } footer: {
            Text("Builds a small guest app that asks for the camera, microphone, photo library, location and speech recognition in turn. Answer each prompt, pick a photo (or Skip), then come back here. Share the results with Share All Runs in Settings › Developer.")
        }
        if !runner.status.isEmpty { Section("Status") { Text(runner.status) } }
        if let record = runner.record {
            Section("Verdicts") {
                ForEach(FrameworkProbeStepName.allCases, id: \.self) { name in
                    LabeledContent(name.rawValue.capitalized) { Text(Self.label(record.verdict(of: name))) }
                }
            }
            Section("Run") {
                if let seconds = record.buildSeconds {
                    LabeledContent("Build", value: String(format: "%.1f s (%@ module cache)", seconds, record.coldModuleCache ? "cold" : "warm"))
                }
                LabeledContent("Finished", value: record.finished ? "yes" : "no")
            }
        }
    }

    private static func label(_ verdict: FrameworkProbeVerdict) -> String {
        switch verdict {
        case .works: "Works"
        case .deniedAfterPrompt: "Denied after prompt"
        case .deniedNoPrompt: "Denied, no prompt"
        case .promptedNoCapture: "Allowed, nothing captured"
        case .notRun: "Not run"
        }
    }
}
