import Foundation

/// `appwright://run/<projectID>`: opens a project's last build without rebuilding. Everything else returns nil so it can
/// fall through to the other link handlers.
public enum RunLink {
    public static let host = "run"

    public static func url(projectID: UUID) -> URL {
        var parts = URLComponents()
        parts.scheme = AgentDeepLink.scheme; parts.host = host; parts.path = "/" + projectID.uuidString
        return parts.url!
    }

    public static func projectID(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == AgentDeepLink.scheme, url.host()?.lowercased() == host else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count == 1, url.pathComponents.first == "/" else { return nil }
        return UUID(uuidString: components[0])
    }
}

/// What a run link means right now. Decided when it is delivered, not when it arrives, so it sees the current state.
public enum RunLinkOutcome: Equatable, Sendable {
    /// An installed build exists: launch it.
    case launch(projectID: UUID, bundleID: String)
    /// The project exists but was never built (or its app was deleted): open it and say so.
    case needsBuild(projectID: UUID)
    /// No such project: show the Apps home screen and say so.
    case unknown
}

public struct RunLinkResolver {
    let project: (UUID) -> Project?
    let isInstalled: (String) -> Bool

    public init(project: @escaping (UUID) -> Project?, isInstalled: @escaping (String) -> Bool) {
        self.project = project
        self.isInstalled = isInstalled
    }

    public func outcome(for projectID: UUID) -> RunLinkOutcome {
        guard let project = project(projectID) else { return .unknown }
        return isInstalled(project.bundleID) ? .launch(projectID: projectID, bundleID: project.bundleID)
                                             : .needsBuild(projectID: projectID)
    }
}

/// Text for the user when a run link or the Open App intent can't do what it was asked.
public enum RunLinkError: Error, Equatable, LocalizedError {
    case noSuchApp

    public static let noSuchAppMessage = "That app no longer exists."
    public static let needsBuildMessage = "Build this app first."

    public var errorDescription: String? { Self.noSuchAppMessage }
}
