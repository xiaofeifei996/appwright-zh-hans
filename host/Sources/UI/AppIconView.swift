import EditRunKit
import SwiftUI

extension AppTint {
    /// System colours, so each adapts to light and dark mode.
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .cyan: .cyan
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        }
    }

    /// White on most tints; the light ones (yellow, mint, cyan) get a dark glyph for contrast.
    var glyphColor: Color {
        switch self {
        case .yellow, .mint, .cyan: Color.black.opacity(0.72)
        default: .white
        }
    }

    var displayName: String { rawValue.capitalized }
}

/// The icon's artwork edge to edge: its SF Symbol on its tint, square and opaque. iOS applies its own mask to
/// full-bleed art (a Home Screen icon), so this is what gets exported; `AppIconView` rounds it for in-app use.
struct AppIconArt: View {
    let icon: AppIcon
    let size: CGFloat

    var body: some View {
        Rectangle()
            .fill(icon.tint.color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: icon.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(icon.tint.glyphColor)
            }
    }
}

/// The app's icon: its SF Symbol on its tint, in the rounded square iOS uses for app icons.
struct AppIconView: View {
    let icon: AppIcon
    var size: CGFloat = 64

    var body: some View {
        AppIconArt(icon: icon, size: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                    .strokeBorder(.black.opacity(0.08), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}
