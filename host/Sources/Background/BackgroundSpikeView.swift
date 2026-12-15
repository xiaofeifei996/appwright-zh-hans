import SwiftUI

/// Settings › Developer › Background Spike. Remove after the Phase 0 verdict (plan, Chunk D).
struct BackgroundSpikeView: View {
    @Environment(BackgroundSpikeOwner.self) private var owner
    let env: EditorEnvironment
    @State private var isLong = false
    @State private var isTickMode = false

    private var spike: BackgroundSpike { owner.spike(for: env) }

    var body: some View {
        Form {
            Section {
                Toggle("Long run (30 rounds)", isOn: $isLong)
                Toggle("Tick mode (progress +1 unit per second)", isOn: $isTickMode)
                Button("Run (stay here)") { start() }.disabled(spike.isRunning)
                Button("Run, then leave the app") { start() }.disabled(spike.isRunning)
            } footer: {
                Text("Both buttons run the same scenario. For the second, tap Run, then go Home and lock the phone. About 3 minutes. No API key is used.")
            }
            Section("Status") {
                if !spike.status.isEmpty { Text(spike.status) }
                if let last = spike.lastSummary { Text(last).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Background Spike")
    }

    private func start() {
        var options = BackgroundSpike.Options()
        if isLong { options.rounds = 30 }
        options.tickMode = isTickMode
        spike.start(options)
    }
}
