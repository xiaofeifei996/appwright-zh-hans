import SwiftUI

/// The stage 1–2 spike UI (samples, Gate 0, spawn probe, run export), presented full screen
/// from Settings › Developer.
struct LabView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ContentView(onDone: { dismiss() })
    }
}
