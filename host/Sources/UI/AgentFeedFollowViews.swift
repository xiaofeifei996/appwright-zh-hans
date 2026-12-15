import EditRunKit
import SwiftUI

// The chat feed's bottom-following (see `AgentFeedFollow`): the scroll observers that feed it and the Jump to Latest
// button.

extension View {
    /// Keeps `follow` up to date with the reader's scrolling. Needs iOS 18's scroll phase and geometry observers;
    /// on iOS 17 the feed keeps following the bottom as it always did.
    @ViewBuilder func tracksFeedFollow(_ follow: Binding<AgentFeedFollow>) -> some View {
        if #available(iOS 18, *) {
            modifier(AgentFeedFollowTracking(follow: follow))
        } else {
            self
        }
    }
}

@available(iOS 18, *)
private struct AgentFeedFollowTracking: ViewModifier {
    @Binding var follow: AgentFeedFollow

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase, context in
                let isReaderDriven = phase == .tracking || phase == .interacting || phase == .decelerating
                if isReaderDriven, !follow.isInteracting {
                    follow = follow.interactionBegan()
                } else if !isReaderDriven, follow.isInteracting {
                    follow = follow.interactionEnded(distanceFromBottom: Self.distanceFromBottom(context.geometry))
                }
            }
            .onScrollGeometryChange(for: Double.self, of: Self.distanceFromBottom) { _, distance in
                let next = follow.scrolled(distanceFromBottom: distance)
                if next != follow { follow = next }
            }
    }

    /// Points between the bottom of the visible area and the furthest the list can scroll.
    private static func distanceFromBottom(_ geometry: ScrollGeometry) -> Double {
        let maxOffset = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
        return max(0, maxOffset - geometry.contentOffset.y)
    }
}

/// A small round button over the bottom of the feed that scrolls back to the newest row and resumes following.
struct AgentJumpToLatestButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Jump to Latest", systemImage: "arrow.down")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
        }
        .buttonBorderShape(.circle)
        .jumpButtonStyle()
        .padding(.bottom, 12)
    }
}

private extension View {
    @ViewBuilder func jumpButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass).controlSize(.large)
        } else {
            buttonStyle(.bordered).controlSize(.large).background(.regularMaterial, in: Circle())
        }
    }
}
