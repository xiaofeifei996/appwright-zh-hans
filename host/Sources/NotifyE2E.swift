#if DEBUG
import EditRunKit
import Foundation
import UIKit
import UserNotifications

/// Simulator scenario for guest notifications (P-12), in two launches so the pending state can be read from fresh
/// processes in between (`scripts/sim-notify-e2e.sh`).
///
/// `-notify-e2e`: launch a fake app on the stub runtime whose guest asks for authorization as it starts (through the
/// shipping C core, like the hook), then, as that guest: add a time-interval and a repeating calendar notification,
/// an attachment case (refused), fill the project to its cap and add one more (refused), remove one. Then the sheet's
/// rows, and a pending item's `deepLink` through the notification delegate's route. Authorization is injected as
/// granted (`center(for:)`), so no system alert appears; the real `UNUserNotificationCenter` holds everything else.
/// Writes `Documents/notify-e2e/notify-e2e.json` and `PAUSED`.
///
/// `-notify-e2e-delete`: deletes that project through `ProjectDeletion` and writes `notify-e2e-delete.json` and `DONE`.
@MainActor
final class NotifyE2EScenario: ScriptedScenario {
    static let flag = "-notify-e2e"
    static let deleteFlag = "-notify-e2e-delete"
    static let projectName = "Notify E2E"
    static let folder = "notify-e2e"
    /// Long enough that nothing fires while the script reads the pending state.
    static let interval: TimeInterval = 3_600

    struct Result: Codable {
        var pass = false
        var reasons: [String] = []
        var projectID = ""
        var authorizeReply: String?
        var addReplies: [String?] = []
        var attachmentReply: String?
        var capReply: String?
        var removeReply: String?
        /// The project's pending ids after a removeAll (seq n) and an add (seq n+1) whose file landed first.
        var pendingAfterOutOfOrder: [String] = []
        var pendingAfterRemove = 0
        var sheetTitles: [String] = []
        var sheetRepeatCount = 0
        var routeTakenByRunLinks = false
        var routeOutcome = ""
    }

    struct DeleteResult: Codable {
        var pass = false
        var reasons: [String] = []
        var pendingBefore = 0
        var pendingAfter = -1
    }

    let openProjectID: UUID? = nil
    var initialTab: RootTab? { .apps }

    private let store: ProjectStore
    private let documents: URL
    private let output: URL
    private let deletes: Bool
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL) -> NotifyE2EScenario? {
        if args.contains(deleteFlag) { return NotifyE2EScenario(store: store, documents: documents, deletes: true) }
        guard args.contains(flag) else { return nil }
        return NotifyE2EScenario(store: store, documents: documents, deletes: false)
    }

    /// The scenario's center: Appwright's real one with authorization granted, so the system alert never appears.
    static func center(for args: [String]) -> (any GuestNotificationCenter)? {
        args.contains(flag) || args.contains(deleteFlag) ? GrantedNotificationCenter() : nil
    }

    private init(store: ProjectStore, documents: URL, deletes: Bool) {
        self.store = store
        self.documents = documents
        self.output = documents.appendingPathComponent(Self.folder)
        self.deletes = deletes
        if !deletes { try? FileManager.default.removeItem(at: output) }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // The launch's cover takes the Apps tab off screen, which cancels the caller's task.
        await Task { deletes ? await runDelete(launcher: launcher) : await run(launcher: launcher) }.value
    }

    // MARK: Phase 1

    private func run(launcher: GuestLauncher) async {
        var result = Result()
        defer { finish(result, name: "notify-e2e.json", marker: "PAUSED") }
        try? await Task.sleep(for: UIDemo.settle)
        guard let stub = launcher.runtime as? StubGuestRuntime, let scheduler = launcher.notifications else {
            result.reasons.append("the stub runtime or the notification scheduler isn't installed"); return
        }
        for stale in store.list().projects where stale.name == Self.projectName {
            await scheduler.removeAll(projectID: stale.id)
            try? store.delete(stale.id)
        }
        guard let project = try? store.create(name: Self.projectName) else { result.reasons.append("couldn't create the project"); return }
        result.projectID = project.id.uuidString
        UIDemo.installFake(bundleId: project.bundleID, executable: "NotifyApp", installer: GuestInstaller(root: documents))

        // The guest asks for authorization as soon as it starts, before the host's folder watch may be armed.
        // Numbered like the hook numbers a guest's calls; the host serves them in this order.
        let sequence = Counter()
        stub.script[stub.launches + 1] = StubLaunchScript(notifyRequests: [Self.json(["v": 1, "seq": sequence.next(), "op": "authorize"])])
        let launchNumber = stub.launches + 1
        let record = await launcher.launchInstalled(bundleId: project.bundleID, projectID: project.id)
        guard record.outcome == .launched, let directory = launcher.captureDirectory else {
            result.reasons.append("the app didn't launch (\(record.outcome.rawValue))"); return
        }
        await waitUntil { stub.notifyReplies[launchNumber]?.isEmpty == false }
        result.authorizeReply = stub.notifyReplies[launchNumber]?.first.flatMap { $0.map(Self.text) }

        let sendNumbered = { (body: [String: Any], seq: Int) async -> String? in
            var numbered = body
            numbered["seq"] = seq
            return await StubNotifyClient.send(Self.json(numbered), directory: directory, runId: directory.lastPathComponent).map(Self.text)
        }
        let send = { (body: [String: Any]) async -> String? in await sendNumbered(body, sequence.next()) }

        // removeAll then add, as a guest calls them, but the add's file lands first: the add must survive.
        let removeAllSeq = sequence.next(), freshSeq = sequence.next()
        async let fresh = sendNumbered(Self.add("fresh", title: "Fresh", trigger: ["interval": Self.interval, "repeats": false]), freshSeq)
        try? await Task.sleep(for: .milliseconds(30))
        async let cleared = sendNumbered(["v": 1, "op": "removeAll"], removeAllSeq)
        _ = await (fresh, cleared)
        result.pendingAfterOutOfOrder = await scheduler.pending(projectID: project.id).map(\.id)
        _ = await send(["v": 1, "op": "remove", "ids": ["fresh"]])

        result.addReplies.append(await send(Self.add("water", title: "Drink Water", trigger: ["interval": Self.interval, "repeats": false])))
        result.addReplies.append(await send(Self.add("standup", title: "Standup", trigger: [
            "calendar": ["weekday": 2, "hour": 9, "minute": 25], "repeats": true])))
        var attachment = Self.add("photo", title: "Photo", trigger: ["interval": Self.interval, "repeats": false])
        attachment["unsupported"] = ["attachments"]
        result.attachmentReply = await send(attachment)
        for index in 0..<(GuestNotifyLimits.perProject - 2) {
            _ = await send(Self.add("n\(index)", title: "Reminder \(index)", trigger: ["interval": Self.interval, "repeats": false]))
        }
        result.capReply = await send(Self.add("one-too-many", title: "Over", trigger: ["interval": Self.interval, "repeats": false]))
        result.removeReply = await send(["v": 1, "op": "remove", "ids": ["n0"]])

        let pending = await scheduler.pending(projectID: project.id)
        result.pendingAfterRemove = pending.count
        let rows = GuestNotificationList.rows(pending)
        result.sheetTitles = rows.map(\.title)
        result.sheetRepeatCount = rows.filter { $0.repeatLabel != nil }.count

        await route(project: project, into: &result)
        launcher.stop()
        result.reasons.append(contentsOf: Self.reasons(for: result))
        result.pass = result.reasons.isEmpty
    }

    /// A pending item's `deepLink`, through the delegate's own route, then what the run-link router would do with it.
    private func route(project: Project, into result: inout Result) async {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let request = requests.first(where: { GuestNotificationID.guestID($0.identifier, in: project.id) != nil }),
              let link = (request.content.userInfo[GuestNotificationPlan.deepLinkKey] as? String).flatMap(URL.init(string:)) else {
            result.reasons.append("no pending guest notification carries a deep link"); return
        }
        let runLinks = RunLinkRouter()
        var delivered: UUID?
        runLinks.attach { delivered = $0 }
        result.routeTakenByRunLinks = AgentNotificationDelegate.route(link, agent: AgentDeepLinkRouter(), runLinks: runLinks)
            && delivered == project.id
        let installer = GuestInstaller(root: documents)
        let resolver = RunLinkResolver(project: { [store] in try? store.load($0) },
                                       isInstalled: { (try? installer.installed(bundleId: $0)) != nil })
        result.routeOutcome = switch delivered.map(resolver.outcome(for:)) {
        case .launch?: "launch"
        case .needsBuild?: "needsBuild"
        case .unknown?: "unknown"
        case nil: "none"
        }
    }

    static func reasons(for r: Result) -> [String] {
        var out: [String] = []
        if r.authorizeReply?.contains("\"status\":\"authorized\"") != true { out.append("authorize answered \(r.authorizeReply ?? "nothing")") }
        if r.addReplies.count != 2 || r.addReplies.contains(where: { $0?.contains("\"ok\":true") != true }) {
            out.append("the two adds answered \(r.addReplies)")
        }
        if r.attachmentReply?.contains("Attachments") != true { out.append("the attachment add answered \(r.attachmentReply ?? "nothing")") }
        if r.capReply?.contains("too many scheduled notifications") != true { out.append("the 21st add answered \(r.capReply ?? "nothing")") }
        if r.removeReply?.contains("\"ok\":true") != true { out.append("remove answered \(r.removeReply ?? "nothing")") }
        if r.pendingAfterOutOfOrder != ["fresh"] { out.append("after removeAll then add (add landed first) pending is \(r.pendingAfterOutOfOrder), expected [fresh]") }
        if r.pendingAfterRemove != GuestNotifyLimits.perProject - 1 { out.append("\(r.pendingAfterRemove) pending after the remove, expected 19") }
        if r.sheetTitles.count != r.pendingAfterRemove { out.append("the sheet has \(r.sheetTitles.count) rows") }
        if r.sheetRepeatCount != 1 { out.append("the sheet marks \(r.sheetRepeatCount) rows as repeating, expected 1") }
        if !r.routeTakenByRunLinks { out.append("the delegate's route didn't hand the link to the run-link router") }
        if r.routeOutcome != "launch" { out.append("the run link resolves to \(r.routeOutcome), expected launch") }
        return out
    }

    /// The next request number, from 1, like the hook's per-process counter.
    @MainActor
    final class Counter {
        private var last = 0
        func next() -> Int { last += 1; return last }
    }

    // MARK: Phase 2

    private func runDelete(launcher: GuestLauncher) async {
        var result = DeleteResult()
        defer { finish(result, name: "notify-e2e-delete.json", marker: "DONE") }
        try? await Task.sleep(for: UIDemo.settle)
        guard let scheduler = launcher.notifications,
              let project = store.list().projects.first(where: { $0.name == Self.projectName }) else {
            result.reasons.append("no project or scheduler to delete with"); return
        }
        result.pendingBefore = await scheduler.pending(projectID: project.id).count
        do {
            try await ProjectDeletion.delete(projectID: project.id, store: store, launcher: launcher)
        } catch {
            result.reasons.append("the delete failed: \(error)")
        }
        result.pendingAfter = await scheduler.pending(projectID: project.id).count
        if result.pendingBefore == 0 { result.reasons.append("nothing was pending before the delete") }
        if result.pendingAfter != 0 { result.reasons.append("\(result.pendingAfter) still pending after the delete") }
        result.pass = result.reasons.isEmpty
    }

    // MARK: Helpers

    private static func add(_ id: String, title: String, trigger: [String: Any]) -> [String: Any] {
        ["v": 1, "op": "add", "id": id, "title": title, "body": "From the notify e2e.", "sound": "default",
         "trigger": trigger, "unsupported": [String]()]
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    private static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func finish(_ result: some Encodable, name: String, marker: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent(name)) }
        FileManager.default.createFile(atPath: output.appendingPathComponent(marker).path, contents: Data())
    }
}

/// Appwright's real center for adds, pending and removes; authorization is reported as granted without a prompt.
@MainActor
private final class GrantedNotificationCenter: GuestNotificationCenter {
    private let live = LiveGuestNotificationCenter()
    func authorizationStatus() async -> GuestAuthorizationStatus { .authorized }
    func requestAuthorization() async -> GuestAuthorizationStatus { .authorized }
    func pending() async -> [PendingGuestNotification] { await live.pending() }
    func add(_ plan: GuestNotificationPlan) async throws { try await live.add(plan) }
    func remove(ids: [String]) async { await live.remove(ids: ids) }
}

/// Launch mode `-request-notification-permission`: asks for Appwright's real notification permission as a provisional
/// grant, which needs no alert tap (simctl can't grant notifications, idb can't tap on this Xcode, and the simulator's
/// real center refuses adds without some authorization). Writes `Documents/notify-permission.json` with the status.
@MainActor
enum NotificationPermissionRequest {
    static let flag = "-request-notification-permission"
    static let fileName = "notify-permission.json"

    static func start(documents: URL) {
        Task {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
            let status = await center.notificationSettings().authorizationStatus
            let text = status == .authorized || status == .provisional ? "authorized" : status == .denied ? "denied" : "other(\(status.rawValue))"
            try? Data(#"{"status":"\#(text)"}"#.utf8).write(to: documents.appendingPathComponent(fileName), options: .atomic)
        }
    }
}

/// Launch mode `-dump-guest-notifications`: writes Appwright's pending guest notifications, read in this fresh process,
/// to `Documents/notify-dump.json` (identifier, userInfo, trigger kind and repeats).
@MainActor
enum GuestNotificationDump {
    static let flag = "-dump-guest-notifications"
    static let fileName = "notify-dump.json"

    static func start(documents: URL) {
        Task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let entries: [[String: Any]] = requests.filter { GuestNotificationID.isGuest($0.identifier) }.map { request in
                let kind: String = switch request.trigger {
                case is UNTimeIntervalNotificationTrigger: "interval"
                case is UNCalendarNotificationTrigger: "calendar"
                case nil: "none"
                default: "other"
                }
                let userInfo = request.content.userInfo.reduce(into: [String: String]()) { out, pair in
                    if let key = pair.key as? String, let value = pair.value as? String { out[key] = value }
                }
                return ["id": request.identifier, "userInfo": userInfo, "trigger": kind, "repeats": request.trigger?.repeats ?? false]
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["pending": entries], options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: documents.appendingPathComponent(fileName), options: .atomic)
            }
        }
    }
}
#endif
