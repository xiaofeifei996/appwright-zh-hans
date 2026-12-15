import EditRunKit
import SwiftUI

/// Collapsible issue list docked under the editor. Tapping a row jumps to it.
struct DiagnosticsView: View {
    let diagnostics: [Diagnostic]
    let failureMessage: String?
    let onSelect: (Diagnostic) -> Void
    @Binding var isExpanded: Bool

    static let maxListHeight: CGFloat = 220

    var body: some View {
        VStack(spacing: 0) {
            header
            if isExpanded {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let failureMessage, diagnostics.isEmpty {
                            FailureRow(message: failureMessage)
                        }
                        ForEach(Array(diagnostics.enumerated()), id: \.offset) { index, diagnostic in
                            if index > 0 { Divider().padding(.leading, 44) }
                            DiagnosticRow(diagnostic: diagnostic) { onSelect(diagnostic) }
                        }
                    }
                }
                .frame(maxHeight: Self.maxListHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var header: some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 14) {
                Text("Issues").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                SeverityCount(severity: .error, count: count(.error) + (failureMessage != nil && diagnostics.isEmpty ? 1 : 0))
                SeverityCount(severity: .warning, count: count(.warning))
                Spacer()
                Image(systemName: "chevron.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel(isExpanded ? "Hide issues" : "Show issues")
    }

    private func count(_ severity: Diagnostic.Severity) -> Int {
        diagnostics.filter { $0.severity == severity }.count
    }
}

private struct SeverityCount: View {
    let severity: Diagnostic.Severity
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: severity.symbol)
                .foregroundStyle(count == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(severity.color))
            Text("\(count)")
                .foregroundStyle(count == 0 ? .tertiary : .secondary)
        }
        .font(.subheadline.monospacedDigit())
            .accessibilityLabel(BuildReport.count(count, severity.rawValue))
    }
}

private struct DiagnosticRow: View {
    let diagnostic: Diagnostic
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: diagnostic.severity.symbol)
                    .foregroundStyle(diagnostic.severity.color)
                    .font(.body)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(diagnostic.message)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(location)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(diagnostic.file == nil)
    }

    private var location: String {
        guard let file = diagnostic.file else { return "line \(diagnostic.line)" }
        return "\(file):\(diagnostic.line):\(diagnostic.column)"
    }
}

private struct FailureRow: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: Diagnostic.Severity.error.symbol).foregroundStyle(.red).frame(width: 20)
            Text(message).font(.subheadline)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

extension Diagnostic.Severity {
    var symbol: String {
        switch self {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        }
    }
}
