import EditRunKit
import SwiftUI

/// A written file in the log: its name, +/− counts, a five-block change bar and its size. Tap to open the first
/// changed lines (a thread reopened from disk has counts but no lines, so it doesn't expand).
struct AgentFileCard: View {
    let row: AgentLogRow
    let change: AgentFileChange
    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canExpand: Bool { !change.hunk.isEmpty }

    var body: some View {
        if canExpand {
            Button(action: toggle) { content }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides the changed lines" : "Shows the changed lines")
                .accessibilityAddTraits(.isButton)
        } else {
            content
        }
    }

    private var content: some View {
        IconRow {
            Image(systemName: row.symbol).foregroundStyle(row.tone.color).imageScale(.medium)
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                AgentTitleWithFile(title: row.title, fileName: row.fileName)
                summary
                if isExpanded && canExpand {
                    AgentMiniDiff(lines: change.hunk).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            if canExpand {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Counts, bar and size on one line, or stacked when they don't fit (large text sizes).
    private var summary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { counts; AgentChangeBar(added: change.added, removed: change.removed); size }
            VStack(alignment: .leading, spacing: 4) {
                counts
                HStack(spacing: 8) { AgentChangeBar(added: change.added, removed: change.removed); size }
            }
        }
    }

    private var counts: some View { AgentLineCounts(added: change.added, removed: change.removed, font: .footnote) }

    private var size: some View {
        Text(AgentFormat.bytes(change.bytes)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
    }

    private func toggle() {
        if reduceMotion { isExpanded.toggle() } else { withAnimation(.snappy(duration: 0.25)) { isExpanded.toggle() } }
    }
}

/// The file being typed right now: a spinner, its name, "+N lines" and the newest lines with a caret. An edit shows
/// only "Editing <file>": its typed text is a piece of the file, so there are no lines to count or show.
struct AgentLiveWriteCard: View {
    let preview: ToolInputPreview
    /// The real change against the old file; before it is known the card falls back to the typed line count.
    var change: LiveWriteChange?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            BaselineSpinner(font: .subheadline.weight(.medium)).scaledIconColumn()
            VStack(alignment: .leading, spacing: 4) {
                title
                if let lineLabel {
                    Text(lineLabel).font(.footnote.monospacedDigit().weight(.medium)).foregroundStyle(.green)
                        .contentTransition(.numericText())
                }
                if !preview.tailLines.isEmpty {
                    AgentMiniDiff(lines: preview.tailLines.map(DiffLine.added), isStreaming: true).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["\(preview.verb) \(preview.name ?? "a file")", lineLabel].compactMap { $0 }.joined(separator: ", "))
    }

    /// The name shows once the model has typed it; until then "Writing…" or "Editing…".
    /// The name stays on one line and shortens in the middle, like `AgentFilesLine`, so it never breaks mid-word.
    @ViewBuilder private var title: some View {
        if let name = preview.name {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(preview.verb).foregroundStyle(.primary).fixedSize()
                Text(name).font(.callout.monospaced()).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.middle)
            }
        } else {
            Text(preview.title).foregroundStyle(.primary)
        }
    }

    private var lineLabel: String? {
        guard preview.countsLines else { return nil }
        return (change ?? LiveWriteChange(added: preview.lineCount, removed: nil)).label
    }
}

/// A failed build: its first error inline, and the rest a tap away. Once a later build passes it folds to
/// "Build failed → Fixed", and the errors open on tap.
struct AgentBuildFailedRow: View {
    let row: AgentLogRow
    let failure: AgentBuildFailure
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: [AgentBuildError] {
        failure.isFixed ? (isOpen ? failure.errors : []) : (isOpen ? failure.errors : Array(failure.errors.prefix(1)))
    }

    private var hasMore: Bool { failure.errors.count > (failure.isFixed ? 0 : 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: { if hasMore { toggle() } }) { header }
                .buttonStyle(.plain)
                .accessibilityAddTraits(hasMore ? .isButton : [])
                .accessibilityHint(hasMore ? (isOpen ? "Hides the errors" : "Shows the errors") : "")
            ForEach(Array(shown.enumerated()), id: \.offset) { _, error in
                AgentErrorBox(error: error).padding(.leading, 34)
            }
            if !failure.isFixed, !isOpen, failure.errorCount > 1 {
                Text("\(failure.errorCount - 1) more").font(.footnote).foregroundStyle(.tint).padding(.leading, 34)
            }
        }
        .padding(.vertical, 2)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: failure.isFixed ? "xmark.octagon" : "xmark.octagon.fill")
                .foregroundStyle(failure.isFixed ? Color.secondary : Color.red).scaledIconColumn()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { title; fixedBadge }
                VStack(alignment: .leading, spacing: 4) { title; fixedBadge }
            }
            Spacer(minLength: 8)
            if hasMore {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text("Build failed · \(AgentFormat.count(failure.errorCount, "error"))")
            .foregroundStyle(failure.isFixed ? .secondary : .primary)
    }

    @ViewBuilder private var fixedBadge: some View {
        if failure.isFixed {
            Text("→ Fixed").font(.caption.weight(.semibold)).foregroundStyle(.green)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.green.opacity(0.14), in: Capsule())
        }
    }

    private func toggle() {
        if reduceMotion { isOpen.toggle() } else { withAnimation(.snappy(duration: 0.25)) { isOpen.toggle() } }
    }
}

/// One compile error: message over `file:line:col`, monospaced on a red tint. Long text wraps in full.
struct AgentErrorBox: View {
    let error: AgentBuildError

    private var location: String {
        guard let file = error.file else { return "" }
        return "\(file):\(error.line):\(error.column)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: AgentFormat.breakable(error.message)).font(.footnote.monospaced()).foregroundStyle(.primary)
            if !location.isEmpty {
                Text(verbatim: AgentFormat.breakable(location)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) { Capsule().fill(.red).frame(width: 3).padding(.vertical, 4) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(error.message)" + (location.isEmpty ? "" : ", \(location)"))
    }
}

/// "+27 −6" in green and red, digits rolling as they change.
struct AgentLineCounts: View {
    let added: Int
    let removed: Int
    var font: Font = .subheadline

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "+\(added)").foregroundStyle(.green)
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(.red) }
        }
        .font(font.monospacedDigit().weight(.medium))
        .contentTransition(.numericText())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) lines added" + (removed > 0 ? ", \(removed) removed" : ""))
    }
}

/// GitHub-style blocks: the share of additions and removals in five squares.
struct AgentChangeBar: View {
    let added: Int
    let removed: Int
    private static let blocks = 5

    var body: some View {
        let total = max(added + removed, 1)
        let green = Int((Double(added) / Double(total) * Double(Self.blocks)).rounded())
        let red = min(Self.blocks - green, removed > 0 ? max(1, Self.blocks - green) : 0)
        HStack(spacing: 1.5) {
            ForEach(0..<Self.blocks, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < green ? Color.green : (i < green + red ? Color.red : Color(uiColor: .tertiarySystemFill)))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A few diff lines with + / − gutters on tinted rows. No syntax highlighting.
struct AgentMiniDiff: View {
    let lines: [DiffLine]
    /// Draws a caret after the last line: the file is still streaming.
    var isStreaming = false

    private struct Entry: Identifiable { let id: Int; let line: DiffLine }

    private var entries: [Entry] {
        let indent = lines.map { Self.text(of: $0).prefix { $0 == " " }.count }.min() ?? 0
        return lines.enumerated().map { Entry(id: $0.offset, line: Self.dedent($0.element, by: indent)) }
    }

    var body: some View {
        let shown = entries
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: Self.gutter(entry.line)).foregroundStyle(Self.tint(entry.line)).frame(width: 10)
                    Text(verbatim: Self.text(of: entry.line) + (isStreaming && entry.id == shown.last?.id ? " ▍" : ""))
                        .foregroundStyle(Self.isContext(entry.line) ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.tint(entry.line).opacity(Self.isContext(entry.line) ? 0 : 0.12))
            }
        }
        .font(.caption.monospaced())
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private static func text(of line: DiffLine) -> String {
        switch line { case .context(let t), .added(let t), .removed(let t): t }
    }

    private static func dedent(_ line: DiffLine, by indent: Int) -> DiffLine {
        switch line {
        case .context(let t): .context(String(t.dropFirst(indent)))
        case .added(let t): .added(String(t.dropFirst(indent)))
        case .removed(let t): .removed(String(t.dropFirst(indent)))
        }
    }

    private static func isContext(_ line: DiffLine) -> Bool { if case .context = line { true } else { false } }

    private static func gutter(_ line: DiffLine) -> String {
        switch line { case .added: "+"; case .removed: "−"; case .context: " " }
    }

    private static func tint(_ line: DiffLine) -> Color {
        switch line { case .added: .green; case .removed: .red; case .context: .clear }
    }
}
