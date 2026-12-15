import Foundation
import Testing
@testable import EditRunKit

/// Stands in for UNUserNotificationCenter: pending requests by identifier, and an authorization prompt that stays up
/// until the test answers it.
@MainActor
final class FakeGuestNotificationCenter: GuestNotificationCenter {
    var status: GuestAuthorizationStatus = .notDetermined
    var prompts = 0
    var promptAnswer: GuestAuthorizationStatus = .authorized
    var added: [GuestNotificationPlan] = []
    var pendingByID: [String: PendingGuestNotification] = [:]
    private var promptWaiters: [CheckedContinuation<Void, Never>] = []
    var holdsPrompt = false

    func authorizationStatus() async -> GuestAuthorizationStatus { status }

    func requestAuthorization() async -> GuestAuthorizationStatus {
        prompts += 1
        if holdsPrompt && !released { await withCheckedContinuation { promptWaiters.append($0) } }
        status = promptAnswer
        return status
    }

    private var released = false
    func releasePrompt() { released = true; promptWaiters.forEach { $0.resume() }; promptWaiters = [] }

    func pending() async -> [PendingGuestNotification] { Array(pendingByID.values) }

    func add(_ plan: GuestNotificationPlan) async throws {
        added.append(plan)
        pendingByID[plan.identifier] = PendingGuestNotification(id: plan.identifier, title: plan.title, body: plan.body,
                                                                nextFireDate: nil, repeats: plan.trigger.repeats)
    }

    func remove(ids: [String]) async { ids.forEach { pendingByID[$0] = nil } }

    func seed(_ identifier: String) {
        pendingByID[identifier] = PendingGuestNotification(id: identifier, title: "", body: "", nextFireDate: nil, repeats: false)
    }
}

@MainActor
@Suite struct GuestNotificationSchedulerTests {
    private let center = FakeGuestNotificationCenter()
    private let projectA = UUID(), projectB = UUID()
    private var scheduler: GuestNotificationScheduler { GuestNotificationScheduler(center: center) }

    private func content(_ id: String) -> GuestNotificationContent {
        GuestNotificationContent(id: id, title: "t", subtitle: "", body: "", hasSound: false, badge: nil,
                                 trigger: .interval(5, repeats: false))
    }

    @Test func capsAtTwentyPerProject() async {
        let scheduler = scheduler
        for i in 0..<20 { #expect(await scheduler.add(content("n\(i)"), projectID: projectA) == nil) }
        #expect(await scheduler.add(content("n20"), projectID: projectA) == .tooManyForApp)
        #expect(await scheduler.add(content("n0"), projectID: projectB) == nil)
    }

    @Test func capsAtSixtyAcrossProjects() async {
        let scheduler = scheduler
        for _ in 0..<3 {
            let project = UUID()
            for i in 0..<20 { _ = await scheduler.add(content("n\(i)"), projectID: project) }
        }
        #expect(center.pendingByID.count == 60)
        #expect(await scheduler.add(content("x"), projectID: projectA) == .tooManyTotal)
    }

    @Test func hostNotificationsDontCountTowardTheCap() async {
        let scheduler = scheduler
        for i in 0..<10 { center.seed("studio.blackpaw.agent.\(i)") }
        for i in 0..<20 { _ = await scheduler.add(content("n\(i)"), projectID: projectA) }
        #expect(await scheduler.add(content("n0"), projectID: projectA) == nil)
    }

    @Test func reAddingAnExistingIDReplacesItWithoutCounting() async {
        let scheduler = scheduler
        for i in 0..<20 { _ = await scheduler.add(content("n\(i)"), projectID: projectA) }
        #expect(await scheduler.add(content("n7"), projectID: projectA) == nil)
        #expect(center.pendingByID.count == 20)
    }

    @Test func concurrentAddsStillRespectTheCap() async {
        let scheduler = scheduler
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<30 { group.addTask { @MainActor in _ = await scheduler.add(content("n\(i)"), projectID: projectA) } }
        }
        #expect(center.pendingByID.count == 20)
    }

    @Test func invalidPlansAreRefusedBeforeScheduling() async {
        let bad = GuestNotificationContent(id: "a", title: "t", subtitle: "", body: "", hasSound: false, badge: nil,
                                           trigger: .interval(10, repeats: true))
        #expect(await scheduler.add(bad, projectID: projectA) == .repeatingIntervalTooShort)
        #expect(center.added.isEmpty)
    }

    @Test func removeCantReachAnotherProject() async {
        let scheduler = scheduler
        _ = await scheduler.add(content("shared"), projectID: projectA)
        _ = await scheduler.add(content("shared"), projectID: projectB)
        await scheduler.remove(ids: ["shared"], projectID: projectB)
        #expect(await scheduler.pending(projectID: projectA).map(\.id) == ["shared"])
        #expect(await scheduler.pending(projectID: projectB).isEmpty)
    }

    @Test func removeAllLeavesOtherProjectsAndTheHostAlone() async {
        let scheduler = scheduler
        center.seed("studio.blackpaw.agent.1")
        _ = await scheduler.add(content("a1"), projectID: projectA)
        _ = await scheduler.add(content("a2"), projectID: projectA)
        _ = await scheduler.add(content("b1"), projectID: projectB)
        await scheduler.removeAll(projectID: projectA)
        #expect(Set(center.pendingByID.keys) == ["studio.blackpaw.agent.1", GuestNotificationID.make(projectID: projectB, id: "b1")])
    }

    @Test func pendingIsReportedWithGuestIDs() async {
        let scheduler = scheduler
        _ = await scheduler.add(content("a1"), projectID: projectA)
        #expect(await scheduler.pending(projectID: projectA).map(\.id) == ["a1"])
    }

    @Test func concurrentAuthorizeAsksOnce() async {
        let scheduler = scheduler
        center.holdsPrompt = true
        async let first = scheduler.authorize()
        async let second = scheduler.authorize()
        async let third = scheduler.authorize()
        // Let all three reach the prompt (bounded: a broken scheduler fails the count below rather than hanging).
        for _ in 0..<100 where center.prompts == 0 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        center.releasePrompt()
        let results = await [first, second, third]
        #expect(results == [.authorized, .authorized, .authorized])
        #expect(center.prompts == 1)
        center.promptAnswer = .denied
        #expect(await scheduler.authorize() == .authorized)
        #expect(center.prompts == 1)
    }

    @Test func authorizeDoesntAskWhenAlreadyDecided() async {
        center.status = .denied
        #expect(await scheduler.authorize() == .denied)
        #expect(center.prompts == 0)
    }

    @Test func handleAnswersEachOp() async {
        let scheduler = scheduler
        center.status = .provisional
        #expect(await scheduler.handle(.settings, projectID: projectA) == .ok(status: .provisional))
        #expect(await scheduler.handle(.add(content("a")), projectID: projectA) == .ok(status: nil))
        #expect(await scheduler.handle(.remove(ids: ["a"]), projectID: projectA) == .ok(status: nil))
        #expect(await scheduler.handle(.removeAll, projectID: projectA) == .ok(status: nil))
        #expect(center.prompts == 0)
    }

    @Test func anAddIsAnsweredWhileTheAuthorizationPromptIsUp() async {
        let scheduler = scheduler
        center.holdsPrompt = true
        async let asked = scheduler.authorize()
        for _ in 0..<100 where center.prompts == 0 { await Task.yield() }
        var reply: GuestNotifyReply?
        let adding = Task { @MainActor in reply = await scheduler.handle(.add(content("a")), projectID: projectA) }
        // Bounded: a scheduler that waits on the prompt fails the expectation instead of hanging.
        for _ in 0..<200 where reply == nil { await Task.yield() }
        #expect(reply == .ok(status: nil))
        center.releasePrompt()
        _ = await asked
        await adding.value
    }

    @Test func repliesEncodeToTheWireFormat() throws {
        let ok = try JSONSerialization.jsonObject(with: GuestNotifyReply.ok(status: .authorized).encoded()) as? [String: Any]
        #expect(ok?["ok"] as? Bool == true && ok?["status"] as? String == "authorized")
        let failure = try JSONSerialization.jsonObject(with: GuestNotifyReply.failure(.tooManyForApp).encoded()) as? [String: Any]
        #expect(failure?["ok"] as? Bool == false && failure?["error"] as? String == GuestNotifyError.tooManyForApp.message)
        #expect(GuestNotifyReply.failure(.tooLong("title")).encoded().count <= GuestNotifyLimits.maxReplyBytes)
    }
}
