import AgentActivityModel
import SwiftUI

/// The project's icon: its SF Symbol on its tint, in the rounded square iOS uses for app icons.
struct AgentActivityIcon: View {
    let attributes: AgentActivityAttributes
    var size: CGFloat = 40

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(Color(activityHex: attributes.tintHex).gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: attributes.symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(Color.activityGlyph(onHex: attributes.tintHex))
            }
            .accessibilityHidden(true)
    }
}

/// Turns used out of the cap: a ring that fills as the request goes on, the count in the middle.
struct AgentTurnRing: View {
    let used: Int
    let cap: Int
    let tint: Color
    var size: CGFloat = 40

    private var fraction: Double { min(1, max(0, Double(used) / Double(max(cap, 1)))) }

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: size * 0.11)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(used)")
                .font(.system(size: size * 0.36, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Turn \(used) of \(cap)")
    }
}

/// The phase's symbol and label on one line.
struct AgentPhaseLabel: View {
    let phase: AgentActivityState.Phase
    let tint: Color

    var body: some View {
        Label {
            Text(phase.label)
        } icon: {
            Image(systemName: phase.symbol)
        }
        .foregroundStyle(phase.color(tint: tint))
    }
}

/// The last build's result: a green check or a red cross and how long it took. `compact` is the lock screen's: the
/// title row has little room, so it drops the words.
struct AgentBuildBadgeView: View {
    let badge: BuildBadge
    var compact = false

    var body: some View {
        Label {
            if compact {
                Text("\(badge.seconds)s").monospacedDigit()
            } else {
                Text(badge.succeeded ? "Built in \(badge.seconds)s" : "Build failed · \(badge.seconds)s")
            }
        } icon: {
            Image(systemName: badge.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
        }
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.succeeded ? "Last build succeeded in \(badge.seconds) seconds"
                                            : "Last build failed after \(badge.seconds) seconds")
        .foregroundStyle(badge.succeeded ? Color.green : Color.red)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((badge.succeeded ? Color.green : Color.red).opacity(0.15), in: Capsule())
    }
}
