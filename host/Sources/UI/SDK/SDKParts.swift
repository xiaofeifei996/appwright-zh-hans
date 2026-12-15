import EditRunKit
import SwiftUI

/// The large icon, title and explanation at the top of the setup screen.
struct SDKHeader: View {
    let title: String
    let message: String
    @ScaledMetric(relativeTo: .largeTitle) private var iconSide = 56
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Centred text is hard to read at accessibility sizes, so it lines up on the leading edge there.
    private var alignment: TextAlignment { typeSize.isAccessibilitySize ? .leading : .center }

    var body: some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .center, spacing: 10) {
            Image(systemName: SettingsIcon.iosSDK.symbol)
                .font(.system(size: min(iconSide, 96) * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: min(iconSide, 96), height: min(iconSide, 96))
                .background(SettingsIcon.iosSDK.color.gradient, in: RoundedRectangle(cornerRadius: min(iconSide, 96) * 0.225, style: .continuous))
                .accessibilityHidden(true)
            Text(LocalizedStringKey(title)).font(.title2.bold()).multilineTextAlignment(alignment)
            Text(message).multilineTextAlignment(alignment).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// A labelled progress bar with "12 MB of 309 MB" under it.
struct SDKProgressRow: View {
    let title: String
    let completed: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title)).font(.headline)
            ProgressView(value: Double(min(completed, max(total, 1))), total: Double(max(total, 1)))
            Text("\(SDKSizes.text(completed)) of \(SDKSizes.text(total))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

enum SDKSizes {
    static func text(_ bytes: Int?) -> String {
        guard let bytes, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
    }
}
