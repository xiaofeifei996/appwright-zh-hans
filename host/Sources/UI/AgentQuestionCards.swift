import EditRunKit
import SwiftUI

/// The agent's questions as cards inside the chat's request section: the question, its option chips, a text field
/// when the question takes typed answers, and a "You decide" chip. Meant to sit inside a `List` section.
struct AgentQuestionCards: View {
    let batch: AgentQuestionBatch
    @Binding var draft: AgentAnswerDraft

    var body: some View {
        ForEach(batch.questions, id: \.id) { question in
            AgentQuestionCard(question: question, draft: $draft)
        }
    }
}

private struct AgentQuestionCard: View {
    let question: AgentQuestion
    @Binding var draft: AgentAnswerDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(question.question).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint)
            }
            AgentChipFlow(spacing: 8) {
                ForEach(question.options, id: \.self) { option in
                    AgentChip(title: option, symbol: nil, isSelected: draft.choice(for: question.id) == option) {
                        draft.select(option: option, for: question.id)
                    }
                }
                AgentChip(title: AgentQuestionExchange.youDecide, symbol: "sparkles",
                          isSelected: draft.isYouDecide(question.id)) {
                    draft.setYouDecide(!draft.isYouDecide(question.id), for: question.id)
                }
            }
            if question.allowText {
                TextField(question.options.isEmpty ? "Your answer" : "Or type your own", text: textBinding, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var textBinding: Binding<String> {
        Binding(get: { draft.text(for: question.id) }, set: { draft.setText($0, for: question.id) })
    }
}

/// One selectable answer. Selected chips are filled with the accent colour; the state is also announced.
private struct AgentChip: View {
    let title: String
    let symbol: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Lays chips out left to right and wraps to a new line when the row is full.
private struct AgentChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, placed.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for subview in subviews {
            // Short chips hug their text; one wider than the row takes the full width and wraps its text.
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= width ? ideal : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        return (frames, CGSize(width: usedWidth, height: y + rowHeight))
    }
}

/// An answered batch in a finished request's history: collapsed to a count, opening to question → answer.
struct AgentAnsweredRounds: View {
    let rounds: [[AgentQuestionExchange]]
    @State private var isExpanded = false

    private var count: Int { rounds.reduce(0) { $0 + $1.count } }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(Array(rounds.enumerated()), id: \.offset) { _, round in
                ForEach(Array(round.enumerated()), id: \.offset) { _, exchange in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exchange.question).font(.footnote).foregroundStyle(.secondary)
                        Text(exchange.answer).font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(exchange.question) \(exchange.answer)")
                }
            }
        } label: {
            Label(AgentFormat.count(count, "question") + " answered", systemImage: "questionmark.bubble")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
