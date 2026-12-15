import Testing
import Foundation
import AgentActivityModel
@testable import EditRunKit

// MARK: Fakes

private struct Refused: Error {}
/// The system wouldn't register the task's identifier (an install whose Info.plist doesn't permit it).
private struct RegistrationRefused: BackgroundTaskRefusal { var refusedRegistration: Bool { true } }

/// What the system side was asked to do, in order, across all the fakes.
@MainActor
private final class Order {
    private(set) var events: [String] = []
    func note(_ event: String) { events.append(event) }
    var fromFirstAssertion: [String] { Array(events.drop { $0 != "assertion:begin" }) }
}

@MainActor
private final class FakeHandle: ContinuedTaskHandle {
    let id: String
    private(set) var progress: [(completed: Int, total: Int)] = []
    private(set) var updates: [(title: String, subtitle: String)] = []
    private(set) var completions: [Bool] = []
    private let expire: @MainActor () -> Void
    var order: Order?
    init(id: String, expire: @escaping @MainActor () -> Void) { self.id = id; self.expire = expire }
    func setProgress(completed: Int, total: Int) { progress.append((completed, total)) }
    func update(title: String, subtitle: String) { updates.append((title, subtitle)) }
    func complete(success: Bool) { completions.append(success); order?.note("complete:\(success)") }
    func fireExpire() { expire() }
}

@MainActor
private final class FakeScheduler: ContinuedProcessingScheduling {
    var refuses = false
    var refusesRegistration = false
    /// While set, a submission suspends (as the real one does while it registers) until `releaseHeld()`.
    var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var handles: [FakeHandle] = []
    private(set) var attemptedIDs: [String] = []
    var order: Order?
    func releaseHeld() { holds = false; let waiting = held; held = []; waiting.forEach { $0.resume() } }
    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle {
        attemptedIDs.append(id)
        if holds { await withCheckedContinuation { held.append($0) } }
        if refusesRegistration { throw RegistrationRefused() }
        if refuses { throw Refused() }
        let handle = FakeHandle(id: id, expire: onExpire)
        handle.order = order
        handles.append(handle)
        return handle
    }
}

@MainActor
private final class FakePresenter: AgentActivityPresenting {
    enum Event: Equatable { case start(AgentActivityState), update(AgentActivityState), end(AgentActivityState) }
    var startSucceeds = true
    private(set) var events: [Event] = []
    private(set) var startedAttributes: [AgentActivityAttributes] = []
    var order: Order?
    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> Bool {
        startedAttributes.append(attributes)
        events.append(.start(state)); return startSucceeds
    }
    func update(_ state: AgentActivityState) { events.append(.update(state)); order?.note("activity:\(state.phase.rawValue)") }
    func end(_ state: AgentActivityState) { events.append(.end(state)); order?.note("activity:\(state.phase.rawValue)") }
    func flush() async { order?.note("flush") }
    var latest: AgentActivityState? {
        switch events.last { case .start(let s)?, .update(let s)?, .end(let s)?: s; case nil: nil }
    }
    var endedWith: AgentActivityState.Phase? {
        if case .end(let state)? = events.last { state.phase } else { nil }
    }
}

@MainActor
private final class FakeNotifier: AgentNotifying {
    private(set) var authorizations = 0
    private(set) var posts: [AgentNotification] = []
    var order: Order?
    func requestAuthorization() { authorizations += 1 }
    func post(_ notification: AgentNotification) { posts.append(notification); order?.note("post:\(notification.body)") }
}

@MainActor
private final class FakeWork: BackgroundWorkAsserting {
    private(set) var begun: [String] = []
    private(set) var open = 0
    var order: Order?
    func begin(_ name: String) -> any BackgroundWorkAssertion {
        begun.append(name); open += 1; order?.note("assertion:begin")
        return Assertion(owner: self)
    }
    private final class Assertion: BackgroundWorkAssertion {
        let owner: FakeWork
        var isEnded = false
        init(owner: FakeWork) { self.owner = owner }
        func end() {
            guard !isEnded else { return }
            isEnded = true; owner.open -= 1; owner.order?.note("assertion:end")
        }
    }
}

@MainActor
private final class FakeLifecycle: AppLifecycleObserving { var isForeground = true }

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(by seconds: Double) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// The coalescer's timers, fired by hand.
@MainActor
private final class FakeTimers {
    private var actions: [UUID: @MainActor () -> Void] = [:]
    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> ActivityUpdateCoalescer.Cancel {
        let id = UUID()
        actions[id] = action
        return { [weak self] in self?.actions[id] = nil }
    }
    func fireAll() { let due = actions; actions = [:]; due.values.forEach { $0() } }
}

@MainActor
private final class RunHandler {
    private(set) var requests: [AgentAppRunRequest] = []
    var run: AgentRunHandler {
        { [self] request in
            requests.append(request)
            return AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready", leftOpen: true)
        }
    }
}

private struct FakeBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

// MARK: Rig

private let opus = "claude-opus-5-5"

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String) -> ContentBlock {
    call(id, "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#)
}
private func build(_ id: String) -> ContentBlock { call(id, "build", "{}") }
private func run(_ id: String) -> ContentBlock { call(id, "run", "{}") }
private func ask(_ id: String) -> ContentBlock {
    call(id, "ask_user", #"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false}]}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(input: 10, output: 2), servedModel: opus))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(input: 10, output: 2), servedModel: opus))
private let theme = [AgentAnswer(questionID: "q1", choice: "Dark")]

@MainActor
private final class Rig {
    let scheduler = FakeScheduler()
    let presenter = FakePresenter()
    let notifier = FakeNotifier()
    let work = FakeWork()
    let order = Order()
    let lifecycle = FakeLifecycle()
    let handler = RunHandler()
    let clock = FakeClock()
    let uiClock = FakeClock()
    let timers = FakeTimers()
    let backend: ScriptedBackend
    let defaults: UserDefaults
    private(set) var logged: [String] = []
    private(set) var availabilityChanges: [BackgroundAvailability] = []
    private(set) var coordinator: AgentBackgroundCoordinator!
    private(set) var chat: AgentChat!

    init(_ steps: [ScriptedBackend.Step], withRunHandler: Bool = true,
         counter: AgentSubmissionCounter = AgentSubmissionCounter()) throws {
        backend = ScriptedBackend(steps)
        defaults = UserDefaults(suiteName: "coordinator-tests-\(UUID().uuidString)")!
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("Coord-\(UUID().uuidString)"))
        let project = try store.create(name: "Habits")
        scheduler.order = order; presenter.order = order; notifier.order = order; work.order = order
        coordinator = AgentBackgroundCoordinator(
            projectID: project.id, projectName: "Habits", symbol: "star", tintHex: "#FF9500",
            scheduler: scheduler, presenter: presenter, notifier: notifier, lifecycle: lifecycle, defaults: defaults,
            submissionCounter: counter, work: work,
            now: { [uiClock] in uiClock.now }, schedule: { [timers] delay, action in timers.schedule(delay, action) },
            bundleIdentifier: "studio.blackpaw.appwright",
            cancelRequest: { [unowned self] reason in chat.cancel(reason: reason) },
            log: { [unowned self] in logged.append($0) },
            availabilityChanged: { [unowned self] in availabilityChanges.append($0) })
        let backend = backend, clock = clock
        chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { clock.now },
                         runApp: withRunHandler ? handler.run : nil, foregroundGate: coordinator)
    }

    /// Sends like the host does: tell the coordinator first, then follow the runner the chat made.
    func send(_ prompt: String = "a tracker") async throws -> Task<AgentRequestSummary, any Error> {
        await coordinator.requestStarted()
        let before = chat.currentRunner
        let sending = Task { [chat] in try await chat!.send(prompt, model: opus) }
        try await settle { self.chat.currentRunner !== before }
        coordinator.observe(chat.currentRunner!)
        return sending
    }

    func goBackground() { lifecycle.isForeground = false; coordinator.lifecycleChanged() }
    func goForeground() { lifecycle.isForeground = true; coordinator.lifecycleChanged() }
    /// Delivers the Live Activity updates the coalescer was holding back.
    func flushActivity() { uiClock.advance(by: 2); timers.fireAll() }
}

@MainActor
private func settle(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<20_000 {
        if condition() { return }
        await Task.yield()
    }
    throw SettleTimeout()
}
private struct SettleTimeout: Error {}

/// Lets queued work run, for asserting that something did not happen.
@MainActor
private func letItRun() async { for _ in 0..<200 { await Task.yield() } }

// MARK: Tests

@MainActor @Suite struct AgentBackgroundCoordinatorTests {
    // MARK: Whether background runs are available

    @Test func beforeAnyRequestItIsNotKnown() throws {
        let rig = try Rig([done])
        #expect(rig.coordinator.backgroundAvailability == .unknown)
    }

    @Test func aRefusedRegistrationIsReportedSoTheChatCanSaySo() async throws {
        let rig = try Rig([done])
        rig.scheduler.refusesRegistration = true
        _ = try await rig.send().value
        #expect(rig.coordinator.backgroundAvailability == .registrationRefused)
        #expect(rig.availabilityChanges == [.registrationRefused])
    }

    @Test func aGrantedTaskMeansBackgroundRunsWork() async throws {
        let rig = try Rig([done])
        _ = try await rig.send().value
        #expect(rig.coordinator.backgroundAvailability == .available)
        #expect(rig.availabilityChanges == [.available])
    }

    /// Any other refusal (an older iOS, a busy system) isn't this install's fault, and may pass next time.
    @Test func aRefusalAfterRegisteringIsNotReportedAsUnavailable() async throws {
        let rig = try Rig([done])
        rig.scheduler.refuses = true
        _ = try await rig.send().value
        #expect(rig.coordinator.backgroundAvailability == .unknown)
        #expect(rig.availabilityChanges.isEmpty)
    }

    // MARK: Work after the request stops needing the app

    @Test func askingInTheBackgroundPostsThenFlushesTheActivityThenCompletesTheTaskUnderAnAssertion() async throws {
        let rig = try Rig([tools(ask("a1")), .hang])
        _ = try await rig.send()
        rig.goBackground()
        try await settle { rig.work.open == 0 && !rig.work.begun.isEmpty }

        #expect(rig.order.fromFirstAssertion == ["assertion:begin", "post:1 question needs your answer", "activity:asking",
                                                 "flush", "complete:true", "assertion:end"])
    }

    @Test func readyToTestInTheBackgroundDoesTheSameInTheSameOrder() async throws {
        let rig = try Rig([tools(write("w"), build("b"), run("r")), .hang])
        _ = try await rig.send()
        rig.goBackground()
        try await settle { rig.work.open == 0 && !rig.work.begun.isEmpty }

        #expect(rig.order.fromFirstAssertion == ["assertion:begin", "post:Ready for you to test", "activity:readyToTest",
                                                 "flush", "complete:true", "assertion:end"])
    }

    @Test func finishingInTheBackgroundPostsFlushesTheEndThenCompletesTheTask() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done], withRunHandler: false)
        let sending = try await rig.send()
        rig.goBackground()
        _ = try await sending.value
        try await settle { rig.work.open == 0 && !rig.work.begun.isEmpty }

        let events = rig.order.fromFirstAssertion
        #expect(events.count == 6 && events.first == "assertion:begin" && events.last == "assertion:end")
        #expect(events[1].hasPrefix("post:Done"))
        #expect(Array(events[2...4]) == ["activity:done", "flush", "complete:true"])
    }

    @Test func anExpiryInTheBackgroundRunsTheCancelAndTheStoppedEndUnderAnAssertion() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        rig.goBackground()
        rig.scheduler.handles[0].fireExpire()
        #expect(rig.work.open == 1)
        _ = try await sending.value
        try await settle { rig.work.open == 0 }

        // One held for the expiry itself, one for the cancelled request's end; both are let go after the delivery.
        #expect(rig.order.fromFirstAssertion == ["assertion:begin", "assertion:begin", "activity:stopped", "flush",
                                                 "assertion:end", "assertion:end"])
        #expect(rig.scheduler.handles[0].completions.isEmpty)
    }

    @Test func anAssertionIsNotHeldForARequestThatNeverLeavesTheForeground() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done], withRunHandler: false)
        _ = try await rig.send().value
        try await settle { rig.scheduler.handles[0].completions == [true] }

        #expect(rig.work.open == 0)
    }

    // MARK: Progress ticks

    @Test(arguments: [300, 600]) func aLongTurnKeepsAdvancingOnOneSecondTicks(seconds: Int) async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        let handle = rig.scheduler.handles[0]
        let before = try #require(handle.progress.last?.completed)
        for _ in 0..<seconds { rig.timers.fireAll() }

        let completed = handle.progress.map(\.completed)
        #expect(zip(completed, completed.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(try #require(completed.last) - before == seconds)
        rig.chat.cancel()
        _ = try await sending.value
    }

    @Test func rawStreamDeltasNoLongerMoveTheBarButBuildPhasesDo() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        let handle = rig.scheduler.handles[0]
        let before = handle.progress.count
        rig.coordinator.tick()
        rig.coordinator.tick()
        #expect(handle.progress.count == before + 2)
        rig.chat.cancel()
        _ = try await sending.value
    }

    @Test func ticksStopWhileTheTaskIsCompleteForAPause() async throws {
        let rig = try Rig([tools(ask("a1")), .hang])
        _ = try await rig.send()
        rig.goBackground()
        try await settle { rig.scheduler.handles[0].completions == [true] }
        let count = rig.scheduler.handles[0].progress.count
        for _ in 0..<10 { rig.timers.fireAll() }

        #expect(rig.scheduler.handles[0].progress.count == count)
    }

    // MARK: Attributes

    @Test func aLongProjectNameIsTruncatedInTheActivityAttributes() async throws {
        let scheduler = FakeScheduler()
        let presenter = FakePresenter()
        let coordinator = AgentBackgroundCoordinator(
            projectID: UUID(), projectName: String(repeating: "Wide ", count: 40), symbol: "star", tintHex: "#FF9500",
            scheduler: scheduler, presenter: presenter, notifier: FakeNotifier(), lifecycle: FakeLifecycle(),
            defaults: UserDefaults(suiteName: "coordinator-tests-\(UUID().uuidString)")!,
            submissionCounter: AgentSubmissionCounter(), schedule: { _, _ in {} }, cancelRequest: { _ in })
        await coordinator.requestStarted()

        let name = try #require(presenter.startedAttributes.first?.projectName)
        #expect(name.count <= 64 && name.hasSuffix("…"))
    }

    @Test func abandoningARequestThatNeverGotARunnerEndsTheActivityAndCompletesTheTask() async throws {
        let rig = try Rig([.hang])
        await rig.coordinator.requestStarted()
        try #require(rig.scheduler.handles.count == 1)

        rig.coordinator.requestAbandoned()
        rig.coordinator.requestAbandoned()
        try await settle { rig.scheduler.handles[0].completions == [false] }

        #expect(rig.presenter.endedWith == .stopped)
        #expect(rig.presenter.events.filter { if case .end = $0 { true } else { false } }.count == 1)
        #expect(rig.scheduler.handles[0].completions == [false])
        #expect(rig.notifier.posts.isEmpty)
    }

    @Test func aRefusedSubmissionStillLetsTheRequestSucceedInTheForegroundAndIsLogged() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done])
        rig.scheduler.refuses = true
        let summary = try await rig.send().value

        #expect(summary.outcome == "succeeded")
        #expect(rig.logged.count == 1 && rig.logged[0].hasPrefix(AgentBackgroundCoordinator.backgroundUnavailableNote))
        #expect(rig.logged[0].contains("id=studio.blackpaw.appwright.agent.")
                && rig.logged[0].contains("bundle=studio.blackpaw.appwright") && rig.logged[0].contains("state=foreground"))
        #expect(rig.scheduler.handles.isEmpty)
        #expect(rig.presenter.endedWith == .done)
    }

    @Test func aBackgroundExpiryCancelsTheRequestLeavingAValidThreadAndAStoppedRow() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        rig.goBackground()
        try #require(rig.scheduler.handles.count == 1)
        rig.scheduler.handles[0].fireExpire()
        let summary = try await sending.value

        #expect(summary.outcome == "cancelled")
        #expect(summary.log.filter { $0.kind == .stoppedInBackground }.count == 1)
        let thread = try #require(rig.chat.thread)
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)) == thread)
        #expect(rig.presenter.endedWith == .stopped)
        #expect(rig.notifier.posts.isEmpty)
        #expect(rig.scheduler.handles[0].completions.isEmpty)
    }

    @Test func grantingAndExpiringTheTaskAreLoggedWithWhereTheAppWas() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        #expect(rig.logged == [AgentBackgroundCoordinator.backgroundGrantedNote])
        rig.goBackground()
        rig.scheduler.handles[0].fireExpire()
        _ = try await sending.value
        #expect(rig.logged == [AgentBackgroundCoordinator.backgroundGrantedNote,
                               AgentBackgroundCoordinator.backgroundExpiredNote + " (app away)"])
    }

    @Test func theCoordinatorKnowsWhetherTheAppWasAwayDuringACall() async throws {
        let rig = try Rig([.hang])
        let started = rig.uiClock.now
        #expect(!rig.coordinator.wasAway(since: started))
        rig.uiClock.advance(by: 5)
        rig.goBackground()
        #expect(rig.coordinator.wasAway(since: started))
        rig.uiClock.advance(by: 5)
        rig.goForeground()
        #expect(rig.coordinator.wasAway(since: started))
        rig.uiClock.advance(by: 5)
        #expect(!rig.coordinator.wasAway(since: rig.uiClock.now))
    }

    @Test func aNetworkPauseWhileAwayNotifiesCompletesTheTaskAndResumesWhenTheUserIsBack() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        rig.goBackground()
        let waiting = Task { @MainActor in try await rig.coordinator.waitUntilReady(for: .network) }
        try await settle { rig.scheduler.handles[0].completions == [true] }

        #expect(rig.notifier.posts.map(\.body) == [AgentNotificationPolicy.connectionLostBody])
        rig.flushActivity()
        #expect(rig.presenter.latest?.phase == .thinking)
        #expect(rig.presenter.latest?.line == AgentActivityMapping.waitingForConnectionLine)

        rig.goForeground()
        try await waiting.value
        try await settle { rig.scheduler.attemptedIDs.count == 2 }
        rig.chat.cancel()
        _ = try await sending.value
    }

    @Test func anExpiryWhileTheAppIsOpenDoesNotCancelTheRequest() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        rig.scheduler.handles[0].fireExpire()
        await letItRun()

        #expect(rig.chat.isRunning)
        #expect(rig.logged.count == 3 && rig.logged[1] == AgentBackgroundCoordinator.backgroundExpiredNote + " (app open)"
                && rig.logged[2].hasPrefix(AgentBackgroundCoordinator.backgroundUnavailableNote) && rig.logged[2].contains("task expired"))
        rig.chat.cancel()
        let summary = try await sending.value
        #expect(!summary.log.contains { $0.kind == .stoppedInBackground })
    }

    @Test func askingWhileBackgroundedCompletesTheTaskNotifiesAndAnsweringSubmitsANewOne() async throws {
        let rig = try Rig([tools(ask("a1")), tools(write("w"), build("b")), done])
        let sending = try await rig.send()
        rig.goBackground()
        try await settle { rig.chat.pendingAsk != nil && rig.scheduler.handles[0].completions == [true] }

        #expect(rig.notifier.posts.count == 1)
        #expect(rig.notifier.posts[0].body == "1 question needs your answer")
        #expect(rig.notifier.posts[0].deepLink == AgentDeepLink.url(projectID: UUID(uuidString: rig.notifier.posts[0].threadID)!))
        rig.flushActivity()
        #expect(rig.presenter.latest?.phase == .asking)
        // A task that already completed expires harmlessly.
        rig.scheduler.handles[0].fireExpire()
        await letItRun()
        #expect(rig.chat.pendingAsk != nil)

        rig.goForeground()
        try await rig.chat.answer(theme)
        try await settle { rig.scheduler.handles.count == 2 }
        let ids = rig.scheduler.attemptedIDs
        #expect(ids.count == 2 && ids[0] != ids[1] && ids[0].hasSuffix(".1") && ids[1].hasSuffix(".2"))
        #expect(ids.allSatisfy { $0.hasPrefix("studio.blackpaw.appwright.agent.") })

        let summary = try await sending.value
        #expect(summary.outcome == "succeeded")
        #expect(rig.scheduler.handles[1].completions == [true])
        #expect(rig.notifier.posts.count == 1)
        #expect(rig.presenter.endedWith == .done)
    }

    @Test func aRunWhileBackgroundedWaitsForTheForegroundAndTheSheetThenRunsWithTimeUnchanged() async throws {
        let rig = try Rig([tools(write("w0")), tools(build("b0")), done, tools(write("w"), build("b"), run("r")), done])
        // The first request finishes in the foreground; the second starts there and the user then leaves.
        _ = try await rig.send("first").value
        let sending = try await rig.send("second")
        rig.goBackground()
        try await settle { rig.chat.pausedFor == .run && rig.scheduler.handles[1].completions == [true] }

        #expect(rig.notifier.posts.map(\.body) == ["Ready for you to test"])
        rig.flushActivity()
        #expect(rig.presenter.latest?.phase == .readyToTest)
        rig.clock.advance(by: 600)
        rig.coordinator.sheetVisibilityChanged(false)
        rig.goForeground()
        await letItRun()
        #expect(rig.handler.requests.count == 1)  // only the first request's final check so far
        #expect(rig.chat.pausedFor == .run)

        rig.coordinator.sheetVisibilityChanged(true)
        let summary = try await sending.value

        #expect(rig.handler.requests.count == 2)
        #expect(summary.index == 1 && summary.outcome == "succeeded")
        #expect(rig.chat.currentRunner?.turns == 2)
        #expect(summary.wallTimeSeconds == 0)
        #expect(rig.scheduler.attemptedIDs.count == 3 && rig.scheduler.attemptedIDs[2].hasSuffix(".3"))
        #expect(rig.notifier.posts.count == 1)
    }

    @Test func coordinatorsSharingACounterNeverReuseAnIdentifier() async throws {
        let projectID = UUID()
        let counter = AgentSubmissionCounter()
        let scheduler = FakeScheduler()
        func coordinator() -> AgentBackgroundCoordinator {
            AgentBackgroundCoordinator(
                projectID: projectID, projectName: "Habits", symbol: "star", tintHex: "#FF9500",
                scheduler: scheduler, presenter: FakePresenter(), notifier: FakeNotifier(), lifecycle: FakeLifecycle(),
                defaults: UserDefaults(suiteName: "coordinator-tests-\(UUID().uuidString)")!,
                submissionCounter: counter, schedule: { _, _ in {} }, cancelRequest: { _ in })
        }
        for each in [coordinator(), coordinator(), coordinator()] { await each.requestStarted() }

        #expect(scheduler.attemptedIDs.count == 3)
        #expect(Set(scheduler.attemptedIDs).count == 3)
    }

    @Test func theLiveCounterIsOneProcessWideInstanceThatOnlyCountsUp() {
        #expect(AgentSubmissionCounter.shared === AgentSubmissionCounter.shared)
        let a = AgentSubmissionCounter.shared.next(), b = AgentSubmissionCounter.shared.next()
        #expect(b > a)
    }

    @Test func aSubmissionThatLandsAfterItsPauseEndedIsDiscardedAndReplaced() async throws {
        let rig = try Rig([tools(ask("a1")), .hang], withRunHandler: false)
        rig.scheduler.holds = true
        let starting = Task { await rig.coordinator.requestStarted() }
        try await settle { rig.scheduler.attemptedIDs.count == 1 }
        let before = rig.chat.currentRunner
        let sending = Task { [chat = rig.chat!] in try await chat.send("p", model: opus) }
        try await settle { rig.chat.currentRunner !== before }
        rig.coordinator.observe(rig.chat.currentRunner!)
        // The user leaves during the ask (the in-flight submission is no longer wanted), then returns and answers.
        rig.goBackground()
        try await settle { rig.chat.pendingAsk != nil && !rig.notifier.posts.isEmpty }
        rig.goForeground()
        try await rig.chat.answer(theme)
        await letItRun()
        #expect(rig.scheduler.attemptedIDs.count == 1)

        rig.scheduler.releaseHeld()
        await starting.value
        try await settle { rig.scheduler.handles.count == 2 }
        #expect(rig.scheduler.handles[0].completions == [true])
        #expect(rig.scheduler.handles[1].completions.isEmpty)

        rig.chat.cancel()
        _ = try await sending.value
    }

    @Test func aForegroundExpiryAllowsOneResubmitWhenTheAppNextGoesToTheBackground() async throws {
        let rig = try Rig([.hang])
        let sending = try await rig.send()
        rig.scheduler.handles[0].fireExpire()
        #expect(rig.scheduler.attemptedIDs.count == 1)

        rig.goBackground()
        try await settle { rig.scheduler.handles.count == 2 }
        #expect(rig.chat.isRunning)

        // Only one retry per request: a second foreground expiry does not arm another.
        rig.goForeground()
        rig.scheduler.handles[1].fireExpire()
        rig.goBackground()
        await letItRun()
        #expect(rig.scheduler.attemptedIDs.count == 2 && rig.chat.isRunning)

        rig.chat.cancel()
        _ = try await sending.value
    }

    @Test func aCancelledWaitCannotCancelALaterOne() async throws {
        let rig = try Rig([])
        rig.goBackground()
        let first = Task { try await rig.coordinator.waitUntilReady(for: .run) }
        await letItRun()
        // The first wait is released and cancelled in the same breath, so its cancellation reaches the main actor late,
        // after a second wait has started.
        rig.goForeground()
        rig.goBackground()
        let second = Task { try await rig.coordinator.waitUntilReady(for: .run) }
        first.cancel()
        await letItRun()
        await #expect(throws: CancellationError.self) { try await first.value }

        rig.goForeground()
        try await second.value
    }

    @Test func nothingIsPostedWhileTheAppIsOpen() async throws {
        let rig = try Rig([tools(ask("a1")), tools(write("w"), build("b")), done])
        let sending = try await rig.send()
        try await settle { rig.chat.pendingAsk != nil }
        try await rig.chat.answer(theme)
        _ = try await sending.value

        #expect(rig.notifier.posts.isEmpty)
    }

    @Test func aFailedActivityStartLeavesTheRequestUnaffected() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done])
        rig.presenter.startSucceeds = false
        let summary = try await rig.send().value
        rig.flushActivity()

        #expect(summary.outcome == "succeeded")
        #expect(rig.presenter.events.count == 1)
    }

    @Test func finishingWhileBackgroundedCompletesTheTaskEndsTheActivityAndNotifiesWithTheSummary() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done], withRunHandler: false)
        let sending = try await rig.send()
        rig.goBackground()
        let summary = try await sending.value

        #expect(summary.outcome == "succeeded")
        try await settle { rig.presenter.endedWith != nil }
        #expect(rig.presenter.endedWith == .done)
        #expect(rig.scheduler.handles[0].completions == [true])
        #expect(rig.notifier.posts.map(\.body) == ["Done."])
    }

    @Test func aFailureWhileBackgroundedCompletesTheTaskUnsuccessfullyAndNotifies() async throws {
        let rig = try Rig([.failure(AgentError.http(status: 500, body: "boom"))], withRunHandler: false)
        let sending = try await rig.send()
        rig.goBackground()
        let summary = try await sending.value

        #expect(summary.outcome == "api_error")
        try await settle { rig.presenter.endedWith != nil }
        #expect(rig.presenter.endedWith == .failed)
        #expect(rig.scheduler.handles[0].completions == [false])
        #expect(rig.notifier.posts.count == 1)
    }

    @Test func notificationPermissionIsAskedOnlyOnce() async throws {
        let rig = try Rig([tools(write("w"), build("b")), done, tools(write("w2")), done])
        _ = try await rig.send("one").value
        #expect(rig.notifier.authorizations == 1)
        _ = try await rig.send("two").value
        #expect(rig.notifier.authorizations == 1)
    }

    @Test func progressNeverMovesBackwardsAndUsesTheTurnCap() async throws {
        let rig = try Rig([tools(write("w")), tools(build("b")), done])
        _ = try await rig.send().value
        let reports = rig.scheduler.handles[0].progress

        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.total == AgentRunner.Caps().maxTurns * BackgroundProgressModel.unitsPerTurn })
        #expect(zip(reports, reports.dropFirst()).allSatisfy { $0.completed <= $1.completed })
    }
}
