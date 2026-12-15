import EditRunKit
import SwiftUI

/// Under a run row that drove the app (P-11): one sub-line per step ("Tapped Add", "Tapped Add — not found"), the
/// run's notes ("Hang 2.4 s", "Peak 180 MB") and a row of its pictures, each opening the screenshot viewer.
struct RunStepsDetail: View {
    let row: AgentLogRow

    /// A plain run keeps its single trailing thumbnail; anything with steps, notes or several pictures uses this.
    static func isShown(for row: AgentLogRow) -> Bool {
        !row.stepLines.isEmpty || !row.notes.isEmpty || row.screenshots.count > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !row.stepLines.isEmpty || !row.notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(row.stepLines.enumerated()), id: \.offset) { _, line in
                        Label {
                            Text(line.text)
                        } icon: {
                            Image(systemName: line.isProblem ? "exclamationmark.circle" : "arrow.turn.down.right")
                                .foregroundStyle(line.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                        }
                        .labelStyle(CompactLabelStyle())
                        .accessibilityElement(children: .combine)
                    }
                    ForEach(row.notes, id: \.self) { note in
                        Label(note, systemImage: "gauge.with.dots.needle.67percent")
                            .labelStyle(NoteLabelStyle())
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if !row.screenshots.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { thumbnails }
                    VStack(alignment: .leading, spacing: 8) { thumbnails }
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var thumbnails: some View {
        let count = row.screenshots.count
        ForEach(Array(row.screenshots.enumerated()), id: \.offset) { index, ref in
            RunScreenshotThumbnail(ref: ref, position: count > 1 ? (index + 1, count) : nil)
        }
    }
}

/// A note in the warning colour, so a hang or a big peak stands out from the steps.
private struct NoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title } icon: { configuration.icon.foregroundStyle(.orange) }
            .labelStyle(CompactLabelStyle())
    }
}
