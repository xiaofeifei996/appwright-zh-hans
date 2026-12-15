import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectLaunchClaimsTests {
    let a = UUID(), b = UUID()

    @Test func aRequestIsPendingUntilItFinishes() {
        var claims = ProjectLaunchClaims()
        claims.request(generation: 1, projectID: a)
        #expect(claims.hasPendingLaunch(for: a))
        #expect(!claims.hasPendingLaunch(for: b))
        claims.finish(generation: 1)
        #expect(!claims.hasPendingLaunch(for: a))
    }

    @Test func queuedRequestsForTheSameProjectAreEachTracked() {
        var claims = ProjectLaunchClaims()
        claims.request(generation: 1, projectID: a)
        claims.request(generation: 2, projectID: a)
        claims.finish(generation: 1)
        #expect(claims.hasPendingLaunch(for: a))
        claims.finish(generation: 2)
        #expect(!claims.hasPendingLaunch(for: a))
    }

    @Test func finishingAnUnknownGenerationIsHarmless() {
        var claims = ProjectLaunchClaims()
        claims.request(generation: 1, projectID: a)
        claims.finish(generation: 99)
        #expect(claims.hasPendingLaunch(for: a))
    }

    @Test func aRemovalBlocksOnlyItsOwnProject() {
        var claims = ProjectLaunchClaims()
        claims.beginRemoval(of: a)
        #expect(claims.isRemoving(a))
        #expect(!claims.isRemoving(b))
        claims.endRemoval(of: a)
        #expect(!claims.isRemoving(a))
    }

    @Test func overlappingRemovalsOfOneProjectOnlyEndWhenAllHave() {
        var claims = ProjectLaunchClaims()
        claims.beginRemoval(of: a)
        claims.beginRemoval(of: a)
        claims.endRemoval(of: a)
        #expect(claims.isRemoving(a))
        claims.endRemoval(of: a)
        #expect(!claims.isRemoving(a))
    }
}
