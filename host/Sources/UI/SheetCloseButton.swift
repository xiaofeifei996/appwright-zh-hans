import SwiftUI

/// Dismisses an informational sheet (one where nothing is saved). iOS 26+: the system Close button (xmark).
/// Earlier systems: a "Close" text button. Task sheets keep Cancel and a prominent Save or Start instead.
struct SheetCloseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if #available(iOS 26, *) {
            Button(role: .close) { dismiss() }
        } else {
            Button("Close") { dismiss() }
        }
    }
}

