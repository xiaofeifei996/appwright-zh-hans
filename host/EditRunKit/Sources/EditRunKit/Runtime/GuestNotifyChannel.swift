import Foundation

/// Serves the running guest's notification calls (P-12). The guest's hook writes `notify-<UUID>.json` into its
/// capture folder and waits for `notify-<UUID>.reply`; each `scan` answers the requests waiting there.
///
/// Everything in the folder is the guest's: only names of exactly that shape are looked at, links and other
/// non-regular files are ignored, reads go through `ConfinedFile` with a 16 KB cap, a reply that is already there
/// (planted) is never overwritten and drops its request, and every token is handled at most once. Requests act only
/// inside this channel's project.
///
/// The hook numbers its calls (`seq` 1, 2, 3...) in the guest's call order, and the files can land in any order, so
/// requests reach the scheduler in `seq` order: one whose predecessor hasn't arrived waits up to `orderingGrace` for
/// it, then goes ahead. A predecessor that comes later still is served as it arrives.
@MainActor
public final class GuestNotifyChannel {
    /// The most requests one scan takes on; the rest wait for the next scan (the host's own reply writes trigger one).
    public static let maxPerScan = 64
    /// How long a request waits for a missing predecessor (one the guest took back on a timeout never comes).
    public static let orderingGrace: Duration = .milliseconds(250)

    private typealias Location = (container: URL, path: [String])

    private struct Held {
        let token: String
        let request: GuestNotifyRequest
        let since: ContinuousClock.Instant
    }

    private let captureDirectory: URL
    private let projectID: UUID
    private let scheduler: GuestNotificationScheduler
    private let isAlive: @MainActor () -> Bool
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleep: @MainActor (Duration) async -> Void
    private var handled: Set<String> = []
    private var held: [Int: Held] = [:]
    private var lastReleased = 0

    public init(captureDirectory: URL, projectID: UUID, scheduler: GuestNotificationScheduler,
                isAlive: @escaping @MainActor () -> Bool,
                now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
                sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.captureDirectory = captureDirectory
        self.projectID = projectID
        self.scheduler = scheduler
        self.isAlive = isAlive
        self.now = now
        self.sleep = sleep
    }

    /// Answers every new request in the folder (up to `maxPerScan`) and returns when all of them are answered,
    /// waiting out the ordering grace first if a request is held for a missing predecessor.
    public func scan() async {
        guard isAlive(), let location = GuestCaptureLocation.split(captureDirectory: captureDirectory) else { return }
        var replies = take(location)
        while let wait = graceLeft() {
            await sleep(wait)
            guard isAlive() else { break }
            replies += take(location)
        }
        for reply in replies { await reply.value }
    }

    /// `notify-<UUID>.json` with the UUID in canonical (upper-case) form, as `NSUUID.UUIDString` writes it.
    static func token(of name: String) -> String? {
        let prefix = "notify-", suffix = ".json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let token = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return UUID(uuidString: token)?.uuidString == token ? token : nil
    }

    /// Reads the folder's new requests, then starts every one that may go now. Synchronous, so concurrent scans
    /// never interleave their bookkeeping.
    private func take(_ location: Location) -> [Task<Void, Never>] {
        guard let entries = ConfinedFile.entries(under: location.container, path: location.path) else { return [] }
        let tokens = entries.compactMap { entry -> String? in
            guard let token = Self.token(of: entry.name), !handled.contains(token) else { return nil }
            // A link or anything else at a request's name is the guest's mischief: never read, never answered.
            guard entry.isRegular else { handled.insert(token); return nil }
            return token
        }.prefix(Self.maxPerScan)
        handled.formUnion(tokens)
        var replies: [Task<Void, Never>] = []
        for token in tokens {
            // Nothing may answer before the host does: a reply that is already there was planted.
            guard !exists(location, "notify-\(token).reply") else { removeRequest(token, location); continue }
            guard let data = ConfinedFile.read(under: location.container, path: location.path + [requestName(token)],
                                               maxBytes: GuestNotifyLimits.maxRequestBytes) else {
                // A regular file that can't be read under the cap: oversized (or emptied meanwhile).
                replies.append(answer(token, location, Task { .failure(.tooLarge) }))
                continue
            }
            switch (GuestNotifyRequest.decode(data), GuestNotifyRequest.sequence(of: data)) {
            case (.failure(let error), _):
                replies.append(answer(token, location, Task { .failure(error) }))
            case (.success(let request), let seq?) where seq > lastReleased && held[seq] == nil:
                held[seq] = Held(token: token, request: request, since: now())
            case (.success(let request), _):
                // Unnumbered, a repeat, or late past its turn: nothing to order it against.
                replies.append(answer(token, location, scheduler.begin(request, projectID: projectID)))
            }
        }
        return replies + release(location)
    }

    /// Starts held requests in `seq` order while each is next in line or has waited out the grace.
    private func release(_ location: Location) -> [Task<Void, Never>] {
        var replies: [Task<Void, Never>] = []
        while let seq = held.keys.min(), let next = held[seq],
              seq == lastReleased + 1 || now() - next.since >= Self.orderingGrace {
            held[seq] = nil
            lastReleased = seq
            replies.append(answer(next.token, location, scheduler.begin(next.request, projectID: projectID)))
        }
        return replies
    }

    /// How long until the first held request's grace runs out; nil when nothing is held.
    private func graceLeft() -> Duration? {
        guard let seq = held.keys.min(), let next = held[seq] else { return nil }
        return max(.zero, Self.orderingGrace - (now() - next.since))
    }

    private func answer(_ token: String, _ location: Location, _ reply: Task<GuestNotifyReply, Never>) -> Task<Void, Never> {
        Task { @MainActor in
            let encoded = await reply.value.encoded()
            _ = ConfinedFile.createAtomically(under: location.container, path: location.path + ["notify-\(token).reply"],
                                              contents: encoded)
            removeRequest(token, location)
        }
    }

    private func requestName(_ token: String) -> String { "notify-\(token).json" }

    private func removeRequest(_ token: String, _ location: Location) {
        _ = ConfinedFile.removeRegular(under: location.container, path: location.path + [requestName(token)])
    }

    private func exists(_ location: Location, _ name: String) -> Bool {
        var info = stat()
        let path = location.path.reduce(location.container) { $0.appendingPathComponent($1) }.appendingPathComponent(name)
        return lstat(path.path, &info) == 0
    }
}
