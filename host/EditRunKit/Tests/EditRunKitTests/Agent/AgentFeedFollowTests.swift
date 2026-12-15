import Testing
@testable import EditRunKit

/// Standard chat following: the feed keeps the newest rows in view only while the reader is at (or near) the bottom.
@Suite struct AgentFeedFollowTests {
    private let far = AgentFeedFollow.nearBottom * 10
    private let near = AgentFeedFollow.nearBottom / 2

    @Test func aFreshFeedFollows() {
        #expect(AgentFeedFollow().scrollsOnUpdate)
    }

    @Test func draggingUpAwayFromTheBottomStopsFollowing() {
        let follow = AgentFeedFollow().interactionBegan().scrolled(distanceFromBottom: far)
        #expect(!follow.scrollsOnUpdate)
        #expect(!follow.interactionEnded(distanceFromBottom: far).scrollsOnUpdate)
    }

    @Test func theFeedNeverScrollsWhileTheReaderIsTouchingIt() {
        let follow = AgentFeedFollow().interactionBegan().scrolled(distanceFromBottom: near)
        #expect(follow.isFollowing)
        #expect(!follow.scrollsOnUpdate)
    }

    @Test func newContentPushingTheBottomAwayKeepsFollowing() {
        // Rows arriving grow the content under a following reader; nobody touched the list.
        let follow = AgentFeedFollow().scrolled(distanceFromBottom: far)
        #expect(follow.scrollsOnUpdate)
    }

    @Test func newContentDoesNotResumeFollowingForAReaderWhoScrolledUp() {
        let follow = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
            .scrolled(distanceFromBottom: far * 2)
        #expect(!follow.scrollsOnUpdate)
    }

    @Test func returningToTheBottomResumesFollowing() {
        let away = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
        let back = away.interactionBegan().scrolled(distanceFromBottom: near).interactionEnded(distanceFromBottom: near)
        #expect(back.scrollsOnUpdate)
    }

    @Test func aFlingThatLandsAtTheBottomResumesFollowing() {
        // The finger lifts mid-list; momentum carries the list the rest of the way down.
        let follow = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
            .scrolled(distanceFromBottom: 0)
        #expect(follow.scrollsOnUpdate)
    }

    @Test func liftingTheFingerNearTheBottomFollows() {
        let follow = AgentFeedFollow().interactionBegan().scrolled(distanceFromBottom: far)
            .interactionEnded(distanceFromBottom: near)
        #expect(follow.scrollsOnUpdate)
    }

    @Test func theThresholdIsInclusive() {
        let follow = AgentFeedFollow().interactionBegan()
            .interactionEnded(distanceFromBottom: AgentFeedFollow.nearBottom)
        #expect(follow.scrollsOnUpdate)
    }

    @Test func aNewRequestResumesFollowing() {
        let away = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
        #expect(away.newRequest().scrollsOnUpdate)
    }

    @Test func aNewRequestDuringADragWaitsForTheFingerToLift() {
        let follow = AgentFeedFollow().interactionBegan().scrolled(distanceFromBottom: far).newRequest()
        #expect(follow.isFollowing)
        #expect(!follow.scrollsOnUpdate)
    }

    @Test func jumpingToLatestResumesFollowing() {
        let away = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
        #expect(away.jumpedToLatest().scrollsOnUpdate)
    }

    @Test func theJumpButtonShowsOnlyWhileNotFollowing() {
        let away = AgentFeedFollow().interactionBegan().interactionEnded(distanceFromBottom: far)
        #expect(away.showsJumpToLatest)
        #expect(!AgentFeedFollow().showsJumpToLatest)
        #expect(!away.jumpedToLatest().showsJumpToLatest)
    }
}
