import EditRunKit
import SwiftUI

// Small pieces shared by the agent screens (chat sheet, eval).

struct AgentMetric: View {
    let value: String
    let caption: String
    var isAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(isAlert ? Color.orange : .primary)
                .contentTransition(.numericText())
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A small capsule naming the model, used on the prompt sheet, the eval and the chat.
struct AgentModelBadge: View {
    let model: AgentModel?
    var showsChevron = false

    static func name(_ model: AgentModel?) -> String { model?.displayName ?? "Choose a model" }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles").imageScale(.small)
            Text(Self.name(model))
            if showsChevron { Image(systemName: "chevron.up.chevron.down").imageScale(.small) }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.tint.opacity(0.12), in: Capsule())
    }
}

/// Whether the latest build launched.
struct LaunchLine: View {
    let status: LaunchStatus

    var body: some View {
        switch status {
        case .none, .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Launching the app…").font(.subheadline).foregroundStyle(.secondary)
            }
        case .running:
            Label { Text("App launched") } icon: { Image(systemName: "arrow.up.forward.app").foregroundStyle(.green) }
                .font(.subheadline)
        case .exited:
            Label("App stopped", systemImage: "stop.circle")
                .font(.subheadline).foregroundStyle(.secondary)
        case .blocked(let outcome, let detail):
            Label { Text(PipelineNoticeView.blockedText(outcome, detail)) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.subheadline)
        }
    }
}

struct AgentDiagnosticRow: View {
    let diagnostic: Diagnostic

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: diagnostic.severity.symbol).foregroundStyle(diagnostic.severity.color).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(diagnostic.message).font(.footnote.monospaced()).textSelection(.enabled)
                Text(AgentFormat.location(diagnostic)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// A small spinner that lines up with the first line of text in a `.firstTextBaseline` stack.
/// A `ProgressView` has no text baseline, so it borrows one from a hidden line of text in `font`.
struct BaselineSpinner: View {
    var font: Font = .body

    var body: some View {
        Text(verbatim: "A").font(font).hidden().overlay { ProgressView().controlSize(.small) }
    }
}
