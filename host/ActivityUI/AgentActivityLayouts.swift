import AgentActivityModel
import SwiftUI

/// What the Live Activity shows, one view per presentation. The widget extension wraps them in `ActivityConfiguration`
/// and the app's gallery draws them in mock frames.

/// The lock screen and notification banner. The system caps this at about 160 pt, so the badge sits on the title row
/// beside the ring and the text scales no further than `xxxLarge`.
struct AgentLockScreenView: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityState

    private var tint: Color { Color(activityHex: attributes.tintHex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AgentActivityIcon(attributes: attributes, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(attributes.projectName).font(.headline).lineLimit(1)
                    AgentPhaseLabel(phase: state.phase, tint: tint).font(.subheadline.weight(.medium)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let badge = state.lastBuild { AgentBuildBadgeView(badge: badge, compact: true) }
                AgentTurnRing(used: state.turnsUsed, cap: state.turnCap, tint: state.phase.isFinished ? .secondary : tint, size: 44)
            }
            if !state.line.isEmpty {
                Text(state.line).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The expanded Dynamic Island, as the regions the system lays out around the sensor.
struct AgentExpandedLeading: View {
    let attributes: AgentActivityAttributes
    var body: some View { AgentActivityIcon(attributes: attributes, size: 36) }
}

struct AgentExpandedTrailing: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityState
    var body: some View {
        AgentTurnRing(used: state.turnsUsed, cap: state.turnCap,
                      tint: state.phase.isFinished ? .secondary : Color(activityHex: attributes.tintHex), size: 36)
    }
}

struct AgentExpandedCenter: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityState
    var body: some View {
        VStack(spacing: 1) {
            Text(attributes.projectName).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            AgentPhaseLabel(phase: state.phase, tint: Color(activityHex: attributes.tintHex))
                .font(.caption.weight(.medium)).lineLimit(1)
        }
    }
}

struct AgentExpandedBottom: View {
    let state: AgentActivityState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !state.line.isEmpty { Text(state.line).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
            if let badge = state.lastBuild { AgentBuildBadgeView(badge: badge) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact Dynamic Island: the project's icon on the left, the phase on the right.
struct AgentCompactLeading: View {
    let attributes: AgentActivityAttributes
    var body: some View { AgentActivityIcon(attributes: attributes, size: 22) }
}

struct AgentCompactTrailing: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityState
    var body: some View {
        Image(systemName: state.phase.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(state.phase.color(tint: Color(activityHex: attributes.tintHex)))
            .accessibilityLabel(state.phase.label)
    }
}

/// Minimal Dynamic Island, shared with another activity: just the icon.
struct AgentMinimalView: View {
    let attributes: AgentActivityAttributes
    var body: some View { AgentActivityIcon(attributes: attributes, size: 22) }
}
