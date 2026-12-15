import EditRunKit
import SwiftUI

extension DeveloperToolsGate {
    /// The app's gate: the standard defaults; always open in debug builds.
    static func live() -> DeveloperToolsGate {
        #if DEBUG
        DeveloperToolsGate(storage: UserDefaults.standard, isAlwaysVisible: true)
        #else
        DeveloperToolsGate(storage: UserDefaults.standard, isAlwaysVisible: false)
        #endif
    }
}

/// The confirmation when the seventh tap unlocks the Developer section.
struct DeveloperUnlockedToast: View {
    var body: some View {
        Label("Developer tools are on", systemImage: "hammer.fill")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .modifier(ToastBackground())
            .accessibilityHidden(true)  // Announced instead, so VoiceOver hears it once.
    }
}

private struct ToastBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
