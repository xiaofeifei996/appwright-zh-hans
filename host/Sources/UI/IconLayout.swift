import SwiftUI

/// A leading icon column that grows with Dynamic Type, so the icon keeps its inset and gap to the text at every size.
private struct ScaledIconColumn: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 22

    func body(content: Content) -> some View {
        content.frame(width: width)
    }
}

extension View {
    /// Replaces a fixed `.frame(width: 22)` icon column with one that scales with the text.
    func scaledIconColumn() -> some View { modifier(ScaledIconColumn()) }
}

/// A compact icon + text label (icon close to its text), aligned to the text's first line. Unlike the default
/// Label inside a List row, the icon column is only as wide as the icon.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.accessibilityHidden(true)
            configuration.title
        }
    }
}

/// A leading icon beside its content, or, at accessibility text sizes, the icon above the content. Beside it, the
/// icon column would leave the words a narrow strip that breaks them mid-word; stacked, the text gets the full width.
struct IconRow<Icon: View, Content: View>: View {
    var alignment: VerticalAlignment = .firstTextBaseline
    @ViewBuilder let icon: Icon
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { icon; content }
        } else {
            HStack(alignment: alignment, spacing: 12) { icon.scaledIconColumn(); content }
        }
    }
}
