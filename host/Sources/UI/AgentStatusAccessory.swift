import EditRunKit
import SwiftUI

/// App-wide sign of an agent request away from its project: "Weather Card · Building", "Weather Card · 2 questions".
/// Tapping it opens that project's chat. On iOS 26.1+ it is the tab bar's bottom accessory, which minimizes inline
/// with the bar on scroll, like Music's MiniPlayer. Earlier systems (no accessory, or one that can't be hidden)
/// get a floating bar above the tab bar on each tab's root screen.
extension View {
    /// On the `TabView`: the accessory where the system has one that can come and go.
    @ViewBuilder func agentStatusAccessory(_ status: AgentAccessoryStatus?,
                                           open: @escaping (UUID) -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: status != nil) {
                    if let status { AgentStatusAccessoryContent(status: status, open: open) }
                }
        } else {
            self
        }
    }

    /// On a tab's root screen: the bar above the tab bar where the system has no accessory to use. `isVisible` is
    /// false once something is pushed over the root.
    @ViewBuilder func agentStatusFallbackBar(_ status: AgentAccessoryStatus?, isVisible: Bool = true,
                                             open: @escaping (UUID) -> Void) -> some View {
        if #available(iOS 26.1, *) {
            self
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                if let status, isVisible {
                    AgentStatusRow(status: status, isInline: false) { open(status.projectID) }
                        .frame(minHeight: 52)
                        .background(.regularMaterial, in: Capsule())
                        .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.default, value: status)
        }
    }
}

/// The accessory's content: one line when minimized inline with the tab bar, name over status when expanded.
@available(iOS 26.1, *)
private struct AgentStatusAccessoryContent: View {
    let status: AgentAccessoryStatus
    let open: (UUID) -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        AgentStatusRow(status: status, isInline: placement == .inline) { open(status.projectID) }
    }
}

private struct AgentStatusRow: View {
    let status: AgentAccessoryStatus
    let isInline: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                indicator.frame(width: 24)
                if isInline {
                    Text("\(status.projectName) · \(status.detail)")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(status.projectName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(status.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A bar of fixed height, like the tab bar under it: text stops growing at xxLarge, and the Large Content
        // Viewer shows it at accessibility sizes (touch and hold).
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityShowsLargeContentViewer {
            Label("\(status.projectName) · \(status.detail)", systemImage: status.kind == .asking ? "questionmark.bubble.fill" : "sparkles")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.accessibilityLabel)
        .accessibilityHint("Opens the chat")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("agent-status-accessory")
    }

    @ViewBuilder private var indicator: some View {
        switch status.kind {
        case .asking:
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange).imageScale(.large)
        case .working:
            ProgressView().controlSize(.small)
        }
    }
}
