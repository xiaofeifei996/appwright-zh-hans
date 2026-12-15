import Foundation

/// `appwright://agent/<projectID>`: opens a project's agent sheet. Everything else returns nil so it can fall
/// through to the runtime's own URL handling.
public enum AgentDeepLink {
    public static let scheme = "appwright"
    public static let host = "agent"

    public static func url(projectID: UUID) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = host; parts.path = "/" + projectID.uuidString
        return parts.url!
    }

    public static func projectID(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == host else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count == 1, url.pathComponents.first == "/" else { return nil }
        return UUID(uuidString: components[0])
    }
}
