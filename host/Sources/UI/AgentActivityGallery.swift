#if DEBUG
import AgentActivityModel
import SwiftUI

/// `-ui-demo agent-activity`: the agent's Live Activity layouts drawn in mock frames (the lock screen, and the Dynamic
/// Island expanded, compact and minimal), so they can be screenshotted in light and dark without a device. The views
/// are the widget extension's own (`ActivityUI/`).
struct AgentActivityGallery: View {
    /// The system's cap on a lock-screen Live Activity's height, in points.
    static let lockScreenHeightCap: CGFloat = 160

    /// Draws everything at an accessibility text size, and reports each lock-screen card's height.
    var isLargeText = false

    private static let weather = AgentActivityAttributes(
        projectID: UUID().uuidString, projectName: "Weather Card", symbol: "cloud.sun.fill", tintHex: "#FF9500")
    private static let counter = AgentActivityAttributes(
        projectID: UUID().uuidString, projectName: "Counter", symbol: "plus.circle.fill", tintHex: "#5856D6")

    private static let lockScreen: [(AgentActivityAttributes, AgentActivityState)] = [
        (weather, AgentActivityState(phase: .building, turnsUsed: 7, turnCap: 60,
                                     line: "Rebuilding after fixing 2 errors")),
        (counter, AgentActivityState(phase: .asking, turnsUsed: 9, turnCap: 60,
                                     lastBuild: BuildBadge(succeeded: false, seconds: 9), line: "2 questions for you")),
        (weather, AgentActivityState(phase: .readyToTest, turnsUsed: 12, turnCap: 60,
                                     lastBuild: BuildBadge(succeeded: true, seconds: 14), line: "Ready for you to test")),
        (counter, AgentActivityState(phase: .done, turnsUsed: 14, turnCap: 60,
                                     lastBuild: BuildBadge(succeeded: true, seconds: 11), line: "Built successfully")),
    ]

    private static let island = AgentActivityState(phase: .editing, turnsUsed: 5, turnCap: 60,
                                                   line: "Editing ContentView.swift")

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            LinearGradient(colors: [.blue.opacity(0.28), .purple.opacity(0.28)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .overlay { content }
        .dynamicTypeSize(isLargeText ? .accessibility3 : .large)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            caption("Lock screen")
            ForEach(Array(Self.lockScreen.enumerated()), id: \.offset) { _, item in
                AgentLockScreenView(attributes: item.0, state: item.1)
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(alignment: .topTrailing) { if isLargeText { heightReadout } }
            }
            caption("Dynamic Island").padding(.top, 6)
            expanded
            HStack(spacing: 12) {
                compact
                minimal
            }
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
    }

    /// The card's laid-out height, in red once it passes the system's cap.
    private var heightReadout: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            Text("\(Int(height)) pt")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(height > Self.lockScreenHeightCap ? Color.red : Color.secondary)
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .allowsHitTesting(false)
    }

    private func caption(_ text: String) -> some View {
        Text(text.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    /// The island is always black with light content, in either appearance.
    private var expanded: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                AgentExpandedLeading(attributes: Self.weather)
                Spacer()
                AgentExpandedCenter(attributes: Self.weather, state: Self.island)
                Spacer()
                AgentExpandedTrailing(attributes: Self.weather, state: Self.island)
            }
            AgentExpandedBottom(state: Self.island)
        }
        .padding(18)
        .background(.black, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var compact: some View {
        HStack {
            AgentCompactLeading(attributes: Self.weather)
            Spacer(minLength: 56)
            AgentCompactTrailing(attributes: Self.weather, state: Self.island)
        }
        .padding(.horizontal, 12)
        .frame(width: 210, height: 38)
        .background(.black, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private var minimal: some View {
        AgentMinimalView(attributes: Self.counter)
            .frame(width: 38, height: 38)
            .background(.black, in: Circle())
            .environment(\.colorScheme, .dark)
    }
}
#endif
