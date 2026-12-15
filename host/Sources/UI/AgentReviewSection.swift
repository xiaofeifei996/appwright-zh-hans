import EditRunKit
import SwiftUI

/// The review part of a finished request's card: the Review button, the findings of the latest review (each can be
/// deselected), its cost, and Fix these. One list row.
struct AgentReviewSection: View {
    let request: AgentRequestSummary
    let state: AgentReviewButtonState
    let error: String?
    let onReview: () -> Void
    let onCancel: () -> Void
    let onFix: (Set<Int>) -> Void

    /// Findings the user switched off before Fix these. Reset when a new review replaces the old one (see `.id` below).
    @State private var deselected: Set<Int> = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// A capsule turns into an oval blob around wrapped titles; accessibility sizes get the system rounded rectangle.
    private var wideButtonShape: ButtonBorderShape { dynamicTypeSize.isAccessibilitySize ? .roundedRectangle : .automatic }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if state == .running {
                Text("Reading the changes with fresh eyes…").font(.footnote).foregroundStyle(.secondary)
            }
            if let error { errorRow(error) }
            if let review = request.review { findings(of: review) }
        }
        .padding(.vertical, 4)
        .id(request.review?.reviewedAt)
    }

    // MARK: Header

    private var header: some View {
        // ViewThatFits can't reject the side-by-side layout at accessibility sizes (wrapping text "fits" any width),
        // so those sizes stack title and full-width buttons explicitly.
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { title; controls }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) { title; Spacer(minLength: 8); controls }
                    VStack(alignment: .leading, spacing: 8) { title; HStack(spacing: 12) { controls } }
                }
            }
        }
    }

    private var title: some View { Label("Review", systemImage: "checklist").font(.subheadline.weight(.semibold)) }

    @ViewBuilder private var controls: some View {
        switch state {
        case .running:
            ProgressView().controlSize(.small)
            headerButton("Cancel", action: onCancel)
        case .review:
            headerButton("Review", systemImage: "magnifyingglass", action: onReview)
                .accessibilityHint("Has a fresh reviewer check this request's changes for bugs")
        case .reviewAgain:
            headerButton("Review again", systemImage: "arrow.clockwise", action: onReview)
        case .hidden:
            EmptyView()
        }
    }

    /// The header's secondary action: compact beside the title, full width and regular size at accessibility sizes.
    private func headerButton(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let systemImage { Label(title, systemImage: systemImage).labelStyle(.titleAndIcon) } else { Text(title) }
            }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
        }
        .buttonStyle(.bordered).buttonBorderShape(wideButtonShape)
        .controlSize(dynamicTypeSize.isAccessibilitySize ? .regular : .small)
    }

    private func errorRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
            if state != .running && state != .hidden {
                Button("Retry", systemImage: "arrow.clockwise", action: onReview).buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    // MARK: Findings

    @ViewBuilder private func findings(of review: AgentReview) -> some View {
        if review.findings.isEmpty {
            Label("No problems found", systemImage: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.green)
        } else {
            ForEach(Array(review.findings.enumerated()), id: \.offset) { position, finding in
                FindingRow(finding: finding, isSelected: !deselected.contains(position)) { toggle(position) }
            }
        }
        Text(cost(of: review)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        if state == .reviewAgain, !review.findings.isEmpty {
            let selected = Set(review.findings.indices).subtracting(deselected)
            Button { onFix(selected) } label: {
                Label(selected.isEmpty ? "Fix these" : "Fix these (\(selected.count))", systemImage: "wrench.and.screwdriver")
                    .labelStyle(.titleAndIcon)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(wideButtonShape).controlSize(.large)
            .disabled(selected.isEmpty)
            .accessibilityHint("Asks the agent to fix the selected problems")
        }
    }

    private func toggle(_ position: Int) {
        if deselected.contains(position) { deselected.remove(position) } else { deselected.insert(position) }
    }

    private func cost(of review: AgentReview) -> String {
        let name = ModelMetadataTable.resolve(provider: .anthropic, id: review.model).displayName
        let tokens = AgentFormat.tokens(review.usage.input + review.usage.cacheRead + review.usage.cacheWrite + review.usage.output)
        return "\(name) · \(tokens) tokens · \(Pricing.format(review.costUSD))"
    }
}

private struct FindingRow: View {
    let finding: ReviewFinding
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(finding.severity.rawValue.capitalized)
                            .font(.caption.weight(.semibold)).foregroundStyle(color)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(color.opacity(0.15), in: Capsule())
                        Text(location).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(finding.problem).font(.subheadline).foregroundStyle(.primary)
                    Text("Fix: \(finding.fix)").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityHint("Double tap to \(isSelected ? "leave out of" : "include in") Fix these")
    }

    private var location: String { finding.line.map { "\(finding.file):\($0)" } ?? finding.file }

    private var color: Color {
        switch finding.severity {
        case .high: .red
        case .medium: .orange
        case .low: .secondary
        }
    }
}
