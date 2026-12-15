import Foundation
import Observation

/// Turns `appwright://agent/<id>` links, notification taps and a waiting run's need for the sheet into "show this
/// project's agent sheet". The request stays until the project screen consumes it, so a link that arrives at launch
/// (before any view exists) isn't lost.
///
/// A tap or link is the user's own choice, so it navigates to the project. A run waiting for the sheet is the app's
/// need, not the user's: it only opens the sheet if that project's screen is already up, and never moves the user.
@MainActor @Observable
public final class AgentDeepLinkRouter {
    public struct Request: Equatable, Sendable {
        public let projectID: UUID
        public let serial: Int
        /// The user asked (a link or a notification tap): go to the project, then show the sheet.
        public let navigates: Bool
    }

    public private(set) var request: Request?
    @ObservationIgnored private var serial = 0

    public init() {}

    /// True when `url` was an agent link (handled here); false lets the caller try other handlers.
    @discardableResult
    public func handle(_ url: URL) -> Bool {
        guard let id = AgentDeepLink.projectID(from: url) else { return false }
        post(id, navigates: true)
        return true
    }

    /// The user asked for this project's sheet from inside the app (the accessory); like a link, it never gets withdrawn.
    public func open(projectID: UUID) { post(projectID, navigates: true) }

    /// A run is waiting for the user to open the sheet.
    public func requestSheet(for projectID: UUID) { post(projectID, navigates: false) }

    /// The wait is over. Never drops a request the user made.
    public func withdrawSheetRequest(for projectID: UUID) {
        if let current = request, current.projectID == projectID, !current.navigates { request = nil }
    }

    /// Ignored when a newer request replaced `handled`.
    public func consume(_ handled: Request) {
        if request == handled { request = nil }
    }

    private func post(_ projectID: UUID, navigates: Bool) {
        serial += 1
        request = Request(projectID: projectID, serial: serial, navigates: navigates)
    }
}
