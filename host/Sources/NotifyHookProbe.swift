#if DEBUG
import CoreLocation
import EditRunKit
import Foundation
import os
import UIKit
import UserNotifications

/// Launch mode `-notify-hook-probe` (P-12): installs the shipping guest hook (`osw_notify_install`) in this throwaway
/// app process, on a scratch capture folder that a probe responder answers like the host. Calls every hooked API in
/// both completion and `async` form, the unsupported cases, one unanswered call on a 200 ms timeout, and the unhooked
/// calls (pending, delivered, removing delivered) on the stand-in center, which must answer empty, not crash or hang.
/// Writes `Documents/notify-hook-probe.json`, then exits, so the swizzled center never outlives the probe. It runs inside the
/// app, not LiveProcess, so it can't show LiveProcess-only behaviour. Run it with scripts/sim-notify-hook-probe.sh.
@MainActor
enum NotifyHookProbe {
    static let flag = "-notify-hook-probe"
    static let fileName = "notify-hook-probe.json"

    struct Call: Codable {
        let name: String
        let outcome: String
    }

    struct Result: Codable {
        var calls: [Call] = []
        /// Each request file as the hook wrote it, and whether `GuestNotifyRequest.decode` accepted it.
        var requests: [String] = []
        var requestsDecoded: [Bool] = []
        /// The ops of the step 1 fixtures each accepted request matched.
        var requestOps: [String] = []
        var unsupportedErrors: [String] = []
        var filesWrittenByUnsupported = 0
        var timeoutSettings = ""
        var timeoutAuthorized = true
        var timeoutAddFailed = false
        var originalPendingCount = -1
        /// The unhooked calls on the stand-in center, each answered or not within a second.
        var standInCalls: [Call] = []
        var pass = false
        var reasons: [String] = []
    }

    static func start(documents: URL) {
        Task {
            let result = await run()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(result) {
                try? data.write(to: documents.appendingPathComponent(fileName), options: .atomic)
            }
            exit(0)
        }
    }

    /// Answers the hook's requests like the host's channel, recording each request's bytes first.
    @MainActor
    final class Responder {
        let directory: URL
        var answering = true
        var seen: [String: Data] = [:]
        private var order: [String] = []
        private var task: Task<Void, Never>?

        init(directory: URL) { self.directory = directory }

        var requests: [Data] { order.compactMap { seen[$0] } }

        func start() {
            task = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.answerPending()
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        func stop() { task?.cancel() }

        private func answerPending() {
            guard answering, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names.sorted() where name.hasPrefix("notify-") && name.hasSuffix(".json") {
                let token = String(name.dropFirst("notify-".count).dropLast(".json".count))
                guard seen[token] == nil, let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { continue }
                seen[token] = data
                order.append(token)
                let reply: GuestNotifyReply = switch GuestNotifyRequest.decode(data) {
                case .success(.authorize), .success(.settings): .ok(status: .authorized)
                case .success: .ok(status: nil)
                case .failure(let error): .failure(error)
                }
                try? reply.encoded().write(to: directory.appendingPathComponent("notify-\(token).reply"), options: .atomic)
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }

        func waitForRequests(_ count: Int) async {
            for _ in 0..<300 where requests.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    private static func run() async -> Result {
        var result = Result()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("notify-probe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let responder = Responder(directory: directory)
        responder.start()
        osw_notify_install(directory.path, UUID().uuidString)
        let center = UNUserNotificationCenter.current()

        await callEachAPI(center, responder: responder, into: &result)
        responder.answering = false
        await callUnsupported(center, directory: directory, into: &result)
        responder.answering = true
        await callUnanswered(center, responder: responder, into: &result)

        result.requests = responder.requests.map { String(decoding: $0, as: UTF8.self) }
        result.requestsDecoded = responder.requests.map { (try? GuestNotifyRequest.decode($0).get()) != nil }
        result.requestOps = responder.requests.compactMap { try? GuestNotifyRequest.decode($0).get() }.map(opName)
        result.originalPendingCount = await originalPendingCount()
        result.standInCalls = await callUnhookedOnStandIn()
        responder.stop()
        try? FileManager.default.removeItem(at: directory)
        result.reasons = verdict(result)
        result.pass = result.reasons.isEmpty
        return result
    }

    private static func content(_ title: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "Probe body"
        content.sound = .default
        content.badge = 3
        return content
    }

    private static func callEachAPI(_ center: UNUserNotificationCenter, responder: Responder, into result: inout Result) async {
        let granted: Bool = await withCheckedContinuation { done in
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in done.resume(returning: granted) }
        }
        result.calls.append(Call(name: "authorize(completion)", outcome: "\(granted)"))
        let grantedAsync = (try? await center.requestAuthorization(options: [.alert])) ?? false
        result.calls.append(Call(name: "authorize(async)", outcome: "\(grantedAsync)"))

        let status: UNAuthorizationStatus = await withCheckedContinuation { done in
            center.getNotificationSettings { done.resume(returning: $0.authorizationStatus) }
        }
        result.calls.append(Call(name: "settings(completion)", outcome: name(status)))
        let statusAsync = await center.notificationSettings().authorizationStatus
        result.calls.append(Call(name: "settings(async)", outcome: name(statusAsync)))

        let interval = UNNotificationRequest(identifier: "probe.interval", content: content("Interval"),
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        let addError: Error? = await withCheckedContinuation { done in center.add(interval) { done.resume(returning: $0) } }
        result.calls.append(Call(name: "add(completion)", outcome: addError.map { "\($0)" } ?? "ok"))
        var components = DateComponents()
        components.weekday = 2; components.hour = 9; components.minute = 30
        let calendar = UNNotificationRequest(identifier: "probe.calendar", content: content("Calendar"),
                                             trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true))
        do { try await center.add(calendar); result.calls.append(Call(name: "add(async)", outcome: "ok")) }
        catch { result.calls.append(Call(name: "add(async)", outcome: "\(error)")) }

        let before = responder.requests.count
        center.removePendingNotificationRequests(withIdentifiers: ["probe.interval"])
        center.removeAllPendingNotificationRequests()
        await responder.waitForRequests(before + 2)
        result.calls.append(Call(name: "remove+removeAll", outcome: "\(responder.requests.count - before) requests"))

        // Fire-and-forget removeAll, then an add straight after: the add's seq must come after the removeAll's, or the
        // host could serve them the other way round and drop the new notification.
        center.removeAllPendingNotificationRequests()
        let after = UNNotificationRequest(identifier: afterRemoveAllID, content: content("After"),
                                          trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        let afterError: Error? = await withCheckedContinuation { done in center.add(after) { done.resume(returning: $0) } }
        result.calls.append(Call(name: "removeAll+add", outcome: afterError.map { "\($0)" } ?? "ok"))
    }

    static let afterRemoveAllID = "probe.afterRemoveAll"

    /// Problems with the requests' `seq`: each positive and unique, and the removeAll-then-add pair in call order.
    static func sequenceProblems(_ requests: [String]) -> [String] {
        let objects = requests.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let seqs = objects.compactMap { $0["seq"] as? Int }
        var problems: [String] = []
        if seqs.count != objects.count || seqs.contains(where: { $0 <= 0 }) { problems.append("a request has no positive seq") }
        if Set(seqs).count != seqs.count { problems.append("two requests share a seq: \(seqs)") }
        let addSeq = objects.first { $0["id"] as? String == afterRemoveAllID }?["seq"] as? Int
        let removeAllSeqs = objects.filter { $0["op"] as? String == "removeAll" }.compactMap { $0["seq"] as? Int }
        if let addSeq, let removeAllSeq = removeAllSeqs.filter({ $0 < addSeq }).max(), addSeq == removeAllSeq + 1 {
            return problems
        }
        problems.append("removeAll then add weren't numbered in call order (add \(addSeq.map(String.init) ?? "missing"), removeAll \(removeAllSeqs))")
        return problems
    }

    /// Runs with the responder paused, so any request file the hook wrongly wrote would still be there to count.
    private static func callUnsupported(_ center: UNUserNotificationCenter, directory: URL, into result: inout Result) async {
        var requests: [UNNotificationRequest] = []
        let interval = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        if let attachment = attachment(in: directory) {
            let withAttachment = content("Attachment")
            withAttachment.attachments = [attachment]
            requests.append(UNNotificationRequest(identifier: "u.attachment", content: withAttachment, trigger: interval))
        }
        let sound = content("Sound")
        sound.sound = UNNotificationSound(named: UNNotificationSoundName("chime.caf"))
        requests.append(UNNotificationRequest(identifier: "u.sound", content: sound, trigger: interval))
        let category = content("Category")
        category.categoryIdentifier = "probe.actions"
        requests.append(UNNotificationRequest(identifier: "u.category", content: category, trigger: interval))
        let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: 37.33, longitude: -122.0), radius: 100,
                                      identifier: "probe")
        requests.append(UNNotificationRequest(identifier: "u.location", content: content("Location"),
                                              trigger: UNLocationNotificationTrigger(region: region, repeats: false)))
        requests.append(UNNotificationRequest(identifier: "u.now", content: content("Now"), trigger: nil))
        for request in requests {
            let error: Error? = await withCheckedContinuation { done in center.add(request) { done.resume(returning: $0) } }
            let described = (error as NSError?).map { "\($0.domain): \($0.localizedDescription)" } ?? "no error"
            result.unsupportedErrors.append("\(request.identifier) → \(described)")
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        result.filesWrittenByUnsupported = names.filter { $0.hasPrefix("notify-") && $0.hasSuffix(".json") }.count
    }

    private static func callUnanswered(_ center: UNUserNotificationCenter, responder: Responder, into result: inout Result) async {
        responder.answering = false
        osw_notify_set_reply_timeout_ms(200)
        defer { osw_notify_set_reply_timeout_ms(0); responder.answering = true }
        result.timeoutSettings = name(await center.notificationSettings().authorizationStatus)
        result.timeoutAuthorized = (try? await center.requestAuthorization(options: [.alert])) ?? false
        let interval = UNNotificationRequest(identifier: "probe.timeout", content: content("Timeout"),
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        do { try await center.add(interval) } catch { result.timeoutAddFailed = true }
    }

    /// The calls the hook leaves to the original, made on the stand-in center (uninitialized, as when
    /// `+currentNotificationCenter` raises): each must answer, empty, rather than crash or never call back.
    private static func callUnhookedOnStandIn() async -> [Call] {
        let center = Unmanaged<UNUserNotificationCenter>.fromOpaque(osw_notify_debug_stand_in()).takeUnretainedValue()
        var calls: [Call] = []
        calls.append(Call(name: "pending", outcome: await answered { done in
            center.getPendingNotificationRequests { done("\($0.count)") }
        }))
        calls.append(Call(name: "delivered", outcome: await answered { done in
            center.getDeliveredNotifications { done("\($0.count)") }
        }))
        center.removeDeliveredNotifications(withIdentifiers: ["probe"])
        calls.append(Call(name: "removeDelivered", outcome: "returned"))
        center.removeAllDeliveredNotifications()
        calls.append(Call(name: "removeAllDelivered", outcome: "returned"))
        return calls
    }

    /// The value `start` calls back with, or "no answer" after a second.
    private static func answered(_ start: (@escaping @Sendable (String) -> Void) -> Void) async -> String {
        await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
            let claimed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (String) -> Void = { value in
                if claimed.withLock({ let first = !$0; $0 = true; return first }) { done.resume(returning: value) }
            }
            start(finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish("no answer") }
        }
    }

    /// `pendingNotificationRequests` isn't hooked: it reads the process's real center, which the hook must never reach.
    private static func originalPendingCount() async -> Int {
        await UNUserNotificationCenter.current().pendingNotificationRequests().count
    }

    private static func attachment(in directory: URL) -> UNNotificationAttachment? {
        let url = directory.appendingPathComponent("attachment.png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        guard (try? image.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "probe", url: url)
    }

    private static func name(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .denied: "denied"
        case .notDetermined: "notDetermined"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    private static func opName(_ request: GuestNotifyRequest) -> String {
        switch request {
        case .authorize: "authorize"
        case .settings: "settings"
        case .add(let content):
            switch content.trigger {
            case .interval: "add-interval"
            case .calendar: "add-calendar"
            }
        case .remove: "remove"
        case .removeAll: "removeAll"
        }
    }

    static func verdict(_ result: Result) -> [String] {
        var reasons: [String] = []
        let expected = ["authorize(completion)": "true", "authorize(async)": "true", "settings(completion)": "authorized",
                        "settings(async)": "authorized", "add(completion)": "ok", "add(async)": "ok",
                        "remove+removeAll": "2 requests", "removeAll+add": "ok"]
        for call in result.calls where expected[call.name] != call.outcome {
            reasons.append("\(call.name) gave \(call.outcome), expected \(expected[call.name] ?? "-")")
        }
        if result.calls.count != expected.count { reasons.append("\(result.calls.count) calls ran, expected \(expected.count)") }
        if result.requestsDecoded.contains(false) { reasons.append("a request file the hook wrote doesn't decode") }
        let ops = ["authorize", "authorize", "settings", "settings", "add-interval", "add-calendar", "remove", "removeAll",
                   "removeAll", "add-interval"]
        // The unanswered calls' requests are taken back by the hook, so only the answered ones are recorded.
        // Files can land in any order (the host orders by seq), so the ops are compared as a set and seq checked apart.
        if result.requestOps.sorted() != ops.sorted() { reasons.append("request ops \(result.requestOps), expected \(ops)") }
        reasons += sequenceProblems(result.requests)
        let standIn = ["pending": "0", "delivered": "0", "removeDelivered": "returned", "removeAllDelivered": "returned"]
        if result.standInCalls.count != standIn.count || result.standInCalls.contains(where: { standIn[$0.name] != $0.outcome }) {
            reasons.append("the stand-in's unhooked calls gave \(result.standInCalls.map { "\($0.name)=\($0.outcome)" })")
        }
        if result.unsupportedErrors.count != 5 { reasons.append("\(result.unsupportedErrors.count) unsupported cases ran, expected 5") }
        for line in result.unsupportedErrors where !line.contains("Appwright.Notifications") {
            reasons.append("unsupported case without the hook's error: \(line)")
        }
        if result.filesWrittenByUnsupported != 0 { reasons.append("unsupported cases wrote \(result.filesWrittenByUnsupported) files") }
        if result.timeoutSettings != "denied" { reasons.append("unanswered settings gave \(result.timeoutSettings), expected denied") }
        if result.timeoutAuthorized { reasons.append("unanswered authorize granted") }
        if !result.timeoutAddFailed { reasons.append("unanswered add didn't fail") }
        if result.originalPendingCount != 0 { reasons.append("the process's own center has \(result.originalPendingCount) pending") }
        return reasons
    }
}
#endif
