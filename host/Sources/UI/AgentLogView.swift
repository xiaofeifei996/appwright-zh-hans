import EditRunKit
import SwiftUI

/// The live run log: one scannable row per step, turn headers between, and the text still streaming in.
/// Meant to sit inside a `List` section.
struct AgentLogView: View {
    let rows: [AgentLogRow]
    let stream: AgentStreamText
    /// What the agent is doing now; nil once the run is over (the live row disappears).
    let status: String?

    static let liveRowID = "agent-live-row"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ForEach(rows) { row in
            Group {
                if row.isTurnHeader { AgentTurnHeaderRow(row: row) } else { AgentLogRowView(row: row) }
            }
            .transition(insertion)
        }
        if let status, rows.last?.isPending != true {
            AgentLiveRow(status: status, stream: stream).id(Self.liveRowID)
        }
    }

    /// New rows rise in and fade; with Reduce Motion they only fade.
    private var insertion: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }
}

/// "Turn 2 · 4.2k in · 800 out · $0.02" as a label inside the request's card, the way Weather labels its cards: on
/// the card's own background, so the request stays one rounded group, set apart from the steps by secondary type
/// and the separator above it. No separator below, so the label reads as part of the turn it introduces.
private struct AgentTurnHeaderRow: View {
    let row: AgentLogRow

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 12); detail }
            VStack(alignment: .leading, spacing: 2) { title; detail }
        }
        .frame(maxWidth: .infinity, minHeight: Self.minHeight, alignment: .bottomLeading)
        .turnHeaderInsets()
        .listRowSeparator(.hidden, edges: .bottom)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// Keeps the label at the bottom of the row's minimum height, so the space sits above it (between turns) rather
    /// than between the label and its first step.
    private static let minHeight: CGFloat = 30

    private var title: some View {
        Text(row.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
    }

    private var detail: some View {
        Text(row.detail ?? "").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
    }
}

private extension View {
    /// Less padding below the turn label than a step row has, so it hugs the steps it introduces. iOS 26 can set only
    /// the vertical insets, which keeps the disclosure group's indent; before that the default insets stay.
    @ViewBuilder func turnHeaderInsets() -> some View {
        if #available(iOS 26, *) {
            listRowInsets(.top, 10).listRowInsets(.bottom, 4)
        } else {
            self
        }
    }
}

struct AgentLogRowView: View {
    let row: AgentLogRow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let change = row.fileChange {
            AgentFileCard(row: row, change: change)
        } else if let failure = row.buildFailure {
            AgentBuildFailedRow(row: row, failure: failure)
        } else {
            plainRow
        }
    }

    /// What the user added mid-run, drawn like the request's own prompt: their words in full.
    private var userMessageRow: some View {
        IconRow {
            Image(systemName: row.symbol).foregroundStyle(.tint)
        } content: {
            Text(row.message ?? "").font(.body).textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.title): \(row.message ?? "")")
    }

    @ViewBuilder private var plainRow: some View {
        if row.isUserMessage { userMessageRow } else { standardRow }
    }

    private var standardRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize { stackedStandardRow } else { inlineStandardRow }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: row.screenshot == nil && !RunStepsDetail.isShown(for: row) ? .combine : .contain)
    }

    private var rowText: some View {
        VStack(alignment: .leading, spacing: 3) {
            headline
            if let message = row.message {
                Text(message).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
            if RunStepsDetail.isShown(for: row) { RunStepsDetail(row: row) }
        }
    }

    @ViewBuilder private var rowTrailing: some View {
        if let detail = row.detail {
            Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        }
        if let screenshot = row.screenshot, !RunStepsDetail.isShown(for: row) { RunScreenshotThumbnail(ref: screenshot) }
    }

    /// The default-size layout: icon column, text, then the detail and thumbnail at the trailing edge.
    private var inlineStandardRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            icon.scaledIconColumn()
            rowText
            Spacer(minLength: 8)
            rowTrailing
        }
    }

    /// At accessibility sizes the icon, text, detail and thumbnail stack, so the text keeps the full width.
    private var stackedStandardRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            icon
            rowText
            rowTrailing
        }
    }

    @ViewBuilder private var icon: some View {
        if row.isPending {
            BaselineSpinner()
        } else {
            Image(systemName: row.symbol).foregroundStyle(row.tone.color).imageScale(.medium)
        }
    }

    private var headline: some View {
        AgentTitleWithFile(title: row.title, fileName: row.fileName,
                           titleStyle: row.isPending ? .secondary : .primary)
    }
}

/// A step's title and the file or domain it names. The name stays on one line and shortens in the middle, like
/// `AgentFilesLine` and the live write card, so it never breaks mid-word at large text sizes; the verb wraps instead.
struct AgentTitleWithFile: View {
    let title: String
    let fileName: String?
    var titleStyle: HierarchicalShapeStyle = .primary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At accessibility sizes one line holds only a few characters, so a long name may take two before it shortens.
    private var nameLineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 3 : 1 }

    var body: some View {
        if let fileName {
            // Beside the verb when the whole name fits; otherwise under it, where the name has the full width and
            // only a very long one is shortened in the middle.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) { verb; name(fileName).fixedSize() }
                VStack(alignment: .leading, spacing: 2) { verb; name(fileName).lineLimit(nameLineLimit).truncationMode(.middle) }
            }
        } else {
            verb
        }
    }

    private var verb: some View { Text(title).foregroundStyle(titleStyle) }

    private func name(_ text: String) -> some View {
        Text(text).font(.callout.monospaced()).foregroundStyle(.primary)
    }
}

/// What the model is saying right now, or a spinner and the status while it thinks.
private struct AgentLiveRow: View {
    let status: String
    let stream: AgentStreamText

    var body: some View {
        if let write = stream.liveWrite {
            AgentLiveWriteCard(preview: write, change: stream.liveChange)
        } else {
            thinkingRow
        }
    }

    private var thinkingRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            BaselineSpinner(font: .subheadline.weight(.medium)).scaledIconColumn()
            VStack(alignment: .leading, spacing: 4) {
                Text(stream.isThinking || stream.text.isEmpty ? "\(status)…" : status)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                if !stream.text.isEmpty {
                    Text(verbatim: stream.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(5, reservesSpace: false)
                        .truncationMode(.head)
                        .contentTransition(.opacity)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

extension AgentLogRow.Tone {
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .accent: .accentColor
        case .success: .green
        case .failure: .red
        case .warning: .orange
        case .muted: Color(uiColor: .tertiaryLabel)
        }
    }
}
