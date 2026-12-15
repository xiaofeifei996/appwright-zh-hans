import EditRunKit
import SwiftUI

extension EnvironmentValues {
    /// The entries What's New shows; a screenshot scene replaces them.
    @Entry var whatsNewEntries: [WhatsNew.Entry] = WhatsNew.entries
}

#if DEBUG
extension WhatsNew {
    /// Every shipped entry names a real SF Symbol; a typo would otherwise render an empty gap.
    @MainActor static func assertSymbolsExist() {
        for feature in entries.flatMap(\.features) {
            assert(UIImage(systemName: feature.symbol) != nil, "Unknown SF Symbol '\(feature.symbol)' in What's New")
        }
    }
}
#endif

/// The running build number from the bundle (`CFBundleVersion`); 0 when it isn't a number, which shows nothing.
enum AppBuild {
    static var current: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }
}

/// What the launch sheet shows, as an item so the entries travel with the presentation.
struct WhatsNewPresentation: Identifiable {
    let entries: [WhatsNew.Entry]
    var id: Int { entries.first?.build ?? 0 }
}

/// The launch sheet: a large title, one group per missed entry, and a Continue button pinned at the bottom.
struct WhatsNewSheet: View {
    let entries: [WhatsNew.Entry]
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("What's New in Appwright")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                WhatsNewGroups(entries: entries, showsHeaders: entries.count > 1)
            }
            .padding(.horizontal, 24)
            .padding(.top, 40)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: onContinue) {
                Text("Continue").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .presentationDetents([.large])
    }
}

/// Settings → About → What's New: every entry, newest first. The navigation bar's back button leaves it.
struct WhatsNewHistoryView: View {
    @Environment(\.whatsNewEntries) private var entries

    var body: some View {
        ScrollView {
            if entries.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "sparkles")
                    .padding(.top, 60)
            } else {
                WhatsNewGroups(entries: entries, showsHeaders: true)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
            }
        }
        .navigationTitle("What's New")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WhatsNewGroups: View {
    let entries: [WhatsNew.Entry]
    let showsHeaders: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 20) {
                    if showsHeaders {
                        Text(entry.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(entry.features, id: \.title) { WhatsNewFeatureRow(feature: $0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WhatsNewFeatureRow: View {
    let feature: WhatsNew.Feature
    @ScaledMetric(relativeTo: .title2) private var symbolWidth = 40

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: feature.symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: min(symbolWidth, 72))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.headline)
                Text(feature.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
