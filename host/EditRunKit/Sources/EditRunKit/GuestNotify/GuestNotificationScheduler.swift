import Foundation

public enum GuestAuthorizationStatus: String, Equatable, Sendable {
    case authorized, denied, notDetermined, provisional
}

/// One pending notification as the center reports it (`id` is the full, namespaced identifier from the center, or
/// the guest's own id when it comes from `GuestNotificationScheduler.pending(projectID:)`).
public struct PendingGuestNotification: Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    public let nextFireDate: Date?
    public let repeats: Bool

    public init(id: String, title: String, body: String, nextFireDate: Date?, repeats: Bool) {
        self.id = id; self.title = title; self.body = body; self.nextFireDate = nextFireDate; self.repeats = repeats
    }
}

/// Appwright's own notification center, as the scheduler needs it. The live one wraps `UNUserNotificationCenter`.
@MainActor
public protocol GuestNotificationCenter: AnyObject {
    func authorizationStatus() async -> GuestAuthorizationStatus
    /// Shows the system prompt if iOS still will, and returns the resulting status.
    func requestAuthorization() async -> GuestAuthorizationStatus
    /// Every pending request, Appwright's own included.
    func pending() async -> [PendingGuestNotification]
    func add(_ plan: GuestNotificationPlan) async throws
    func remove(ids: [String]) async
}

/// The host's answer to one request, written back as `notify-<token>.reply`.
public enum GuestNotifyReply: Equatable, Sendable {
    case ok(status: GuestAuthorizationStatus?)
    case failure(GuestNotifyError)

    public func encoded() -> Data {
        let object: [String: Any] = switch self {
        case .ok(let status?): ["ok": true, "status": status.rawValue]
        case .ok(nil): ["ok": true]
        case .failure(let error): ["ok": false, "error": error.message]
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(#"{"ok":false}"#.utf8)
    }
}

/// Schedules guest notifications under Appwright's permission, each project inside its own identifier namespace,
/// at most 20 pending per project and 60 across all of them. One instance is shared by every running guest, so
/// adds and removes run one at a time: a burst of adds can't slip past the caps between counting and adding.
@MainActor
public final class GuestNotificationScheduler {
    private let center: any GuestNotificationCenter
    private var authorizing: Task<GuestAuthorizationStatus, Never>?
    private var lastChange: Task<Void, Never>?

    public init(center: any GuestNotificationCenter) {
        self.center = center
    }

    /// The first ask while the status is undetermined shows Appwright's own prompt; concurrent asks share it.
    public func authorize() async -> GuestAuthorizationStatus {
        if let authorizing { return await authorizing.value }
        let current = await center.authorizationStatus()
        guard current == .notDetermined else { return current }
        if let authorizing { return await authorizing.value }
        let center = center
        let task = Task { @MainActor in await center.requestAuthorization() }
        authorizing = task
        let status = await task.value
        authorizing = nil
        return status
    }

    public func settings() async -> GuestAuthorizationStatus {
        if let authorizing { return await authorizing.value }
        return await center.authorizationStatus()
    }

    /// Nil when scheduled; otherwise why not.
    public func add(_ content: GuestNotificationContent, projectID: UUID) async -> GuestNotifyError? {
        await enqueueAdd(content, projectID: projectID).value
    }

    public func remove(ids: [String], projectID: UUID) async {
        await enqueueRemove(ids: ids, projectID: projectID).value
    }

    public func removeAll(projectID: UUID) async {
        await enqueueRemoveAll(projectID: projectID).value
    }

    /// The project's pending notifications, with the guest's own ids.
    public func pending(projectID: UUID) async -> [PendingGuestNotification] {
        await center.pending().compactMap { item in
            GuestNotificationID.guestID(item.id, in: projectID).map {
                PendingGuestNotification(id: $0, title: item.title, body: item.body, nextFireDate: item.nextFireDate,
                                         repeats: item.repeats)
            }
        }
    }

    public func handle(_ request: GuestNotifyRequest, projectID: UUID) async -> GuestNotifyReply {
        await begin(request, projectID: projectID).value
    }

    /// Starts serving `request` and returns its reply to await. Synchronous, so a change (add, remove, removeAll)
    /// takes its place in the queue of changes now: calling `begin` in the guest's call order runs them in that order.
    public func begin(_ request: GuestNotifyRequest, projectID: UUID) -> Task<GuestNotifyReply, Never> {
        switch request {
        case .authorize: return Task { @MainActor in .ok(status: await self.authorize()) }
        case .settings: return Task { @MainActor in .ok(status: await self.settings()) }
        case .add(let content):
            let change = enqueueAdd(content, projectID: projectID)
            // No status: the hook ignores it, and asking could wait on a prompt past the add's reply timeout.
            return Task { @MainActor in await change.value.map(GuestNotifyReply.failure) ?? .ok(status: nil) }
        case .remove(let ids):
            let change = enqueueRemove(ids: ids, projectID: projectID)
            return Task { @MainActor in await change.value; return .ok(status: nil) }
        case .removeAll:
            let change = enqueueRemoveAll(projectID: projectID)
            return Task { @MainActor in await change.value; return .ok(status: nil) }
        }
    }

    private func enqueueAdd(_ content: GuestNotificationContent, projectID: UUID) -> Task<GuestNotifyError?, Never> {
        let plan: GuestNotificationPlan
        switch GuestNotificationPlan.make(content: content, projectID: projectID) {
        case .success(let made): plan = made
        case .failure(let error): return Task { error }
        }
        let center = center
        return enqueue {
            let guestIDs = Set(await center.pending().map(\.id).filter(GuestNotificationID.isGuest))
            if !guestIDs.contains(plan.identifier) {
                let ownCount = guestIDs.filter { GuestNotificationID.guestID($0, in: projectID) != nil }.count
                if ownCount >= GuestNotifyLimits.perProject { return .tooManyForApp }
                if guestIDs.count >= GuestNotifyLimits.total { return .tooManyTotal }
            }
            do { try await center.add(plan) } catch { return .schedulingFailed }
            return nil
        }
    }

    private func enqueueRemove(ids: [String], projectID: UUID) -> Task<Void, Never> {
        let identifiers = ids.map { GuestNotificationID.make(projectID: projectID, id: $0) }
        let center = center
        return enqueue { await center.remove(ids: identifiers) }
    }

    private func enqueueRemoveAll(projectID: UUID) -> Task<Void, Never> {
        let center = center
        return enqueue {
            let mine = await center.pending().map(\.id).filter { GuestNotificationID.guestID($0, in: projectID) != nil }
            if !mine.isEmpty { await center.remove(ids: mine) }
        }
    }

    /// Queues `work` after every change queued before it; the queueing itself is synchronous.
    private func enqueue<T: Sendable>(_ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let previous = lastChange
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        lastChange = Task { @MainActor in _ = await task.value }
        return task
    }
}
