import Foundation

/// Whether the chat feed keeps its newest rows in view, the way chat apps do: it follows the bottom only while the
/// reader is at or near it. Dragging (or flinging) away stops following; coming back to the bottom, starting a new
/// request or tapping Jump to Latest resumes it. Rows arriving under a following reader never stop it, and the feed
/// never scrolls itself while a finger is on the list.
///
/// Distances are in points between the bottom of the visible area and the end of the content.
public struct AgentFeedFollow: Equatable, Sendable {
    /// How close to the end still counts as "at the bottom": about one short row, so a reader resting just above the
    /// end (or a bounce) keeps following.
    public static let nearBottom: Double = 64

    /// Whether new content should be brought into view.
    public let isFollowing: Bool
    /// Whether the reader is dragging the list or it is still coasting from their fling.
    public let isInteracting: Bool

    public init() { self.init(isFollowing: true, isInteracting: false) }

    private init(isFollowing: Bool, isInteracting: Bool) {
        self.isFollowing = isFollowing
        self.isInteracting = isInteracting
    }

    /// Whether a feed update should scroll to the newest row now.
    public var scrollsOnUpdate: Bool { isFollowing && !isInteracting }

    /// Whether to offer the Jump to Latest button.
    public var showsJumpToLatest: Bool { !isFollowing }

    /// The reader put a finger on the list (or it is decelerating from their fling).
    public func interactionBegan() -> AgentFeedFollow {
        AgentFeedFollow(isFollowing: isFollowing, isInteracting: true)
    }

    /// The list came to rest after the reader moved it.
    public func interactionEnded(distanceFromBottom: Double) -> AgentFeedFollow {
        AgentFeedFollow(isFollowing: Self.isNearBottom(distanceFromBottom), isInteracting: false)
    }

    /// The visible area moved relative to the end. While the reader drives it, their position decides; otherwise
    /// (rows arriving, a programmatic scroll, a resize) only reaching the bottom changes anything.
    public func scrolled(distanceFromBottom: Double) -> AgentFeedFollow {
        let nearBottom = Self.isNearBottom(distanceFromBottom)
        let following = isInteracting ? nearBottom : (isFollowing || nearBottom)
        return AgentFeedFollow(isFollowing: following, isInteracting: isInteracting)
    }

    /// A new request started: show it.
    public func newRequest() -> AgentFeedFollow {
        AgentFeedFollow(isFollowing: true, isInteracting: isInteracting)
    }

    /// The reader tapped Jump to Latest.
    public func jumpedToLatest() -> AgentFeedFollow {
        AgentFeedFollow(isFollowing: true, isInteracting: false)
    }

    private static func isNearBottom(_ distance: Double) -> Bool { distance <= nearBottom }
}
