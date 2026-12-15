import EditRunKit
import SwiftUI

/// The agent's reply to a request: its final message, as Markdown, shown in full and selectable.
struct AgentReplyView: View {
    let text: String
    /// Fixed, trailing-aligned marker column so every item's text starts at the same x ("10." fits).
    @ScaledMetric(relativeTo: .body) private var markerWidth: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(AgentMarkdown.blocks(from: text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent reply")
    }

    @ViewBuilder private func view(for block: AgentMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text).font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inline(text).font(.body)
        case .bullet(let text, let indent):
            item(marker: "•", text: text, indent: indent)
        case .numbered(let number, let text, let indent):
            item(marker: "\(number).", text: text, indent: indent)
        case .quote(let text):
            inline(text).font(.body).foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
        case .code(let code):
            Text(verbatim: code).font(.footnote.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .rule:
            Divider()
        }
    }

    private func item(marker: String, text: String, indent: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: marker).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: markerWidth, alignment: .trailing).fixedSize()
            inline(text).font(.body)
        }
        .padding(.leading, CGFloat(indent) * 16)
    }

    /// Bold, italic, code and links inside one block; text that isn't valid Markdown shows as typed.
    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
    }
}
