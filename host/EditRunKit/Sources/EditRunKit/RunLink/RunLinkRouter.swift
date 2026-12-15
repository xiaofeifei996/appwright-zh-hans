import Foundation
import Observation

/// Receives `appwright://run/<id>` links and the Open App intent's requests, and hands each project ID to whoever is
/// attached once the app is ready to act on it. A link that arrives while the app is still starting (a cold launch
/// from a home screen icon) waits, and only the latest waiting link is kept: delivering an older one first would just
/// launch an app the user has already moved past.
@MainActor @Observable
public final class RunLinkRouter {
    public typealias Deliver = @MainActor (UUID) -> Void

    @ObservationIgnored private var pending: UUID?
    @ObservationIgnored private var deliver: Deliver?

    /// Why a link couldn't open its app, for the notice strip on whichever screen it landed on. Cleared by `clearNotice`.
    public private(set) var notice: String?

    public init() {}

    /// True when `url` was a run link (handled here); false lets the caller try other handlers.
    @discardableResult
    public func handle(_ url: URL) -> Bool {
        guard let id = RunLink.projectID(from: url) else { return false }
        open(projectID: id)
        return true
    }

    public func open(projectID: UUID) {
        guard let deliver else { pending = projectID; return }
        deliver(projectID)
    }

    /// The app is ready: deliver what is waiting, then everything that arrives.
    public func attach(_ deliver: @escaping Deliver) {
        self.deliver = deliver
        guard let waiting = pending else { return }
        pending = nil
        deliver(waiting)
    }

    public func detach() { deliver = nil }

    public func show(notice message: String) { notice = message }
    public func clearNotice() { notice = nil }
}
