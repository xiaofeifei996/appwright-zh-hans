import Foundation

/// Identifier naming for continued-processing tasks. The system wants a task identifier to be a child of the app's
/// own bundle ID, and a re-signed install (SideStore and AltStore append the team ID) has a different bundle ID than the build,
/// so the prefix comes from the running bundle.
public enum BackgroundIdentifiers {
    public static let fallbackPrefix = "studio.blackpaw.appwright.agent."

    public static func prefix(bundleID: String?) -> String {
        guard let id = bundleID?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return fallbackPrefix }
        return "\(id).agent."
    }
}

/// The log line for a background request the system didn't take, with what a device run needs to tell why.
public enum BackgroundDiagnostics {
    public static func refusalLine(error: any Error, identifier: String, bundleID: String?, isForeground: Bool) -> String {
        line(detail: describe(error), identifier: identifier, bundleID: bundleID, isForeground: isForeground)
    }

    static func line(detail: String, identifier: String, bundleID: String?, isForeground: Bool) -> String {
        "\(AgentBackgroundCoordinator.backgroundUnavailableNote): \(detail) [id=\(identifier) bundle=\(bundleID ?? "nil") "
            + "state=\(isForeground ? "foreground" : "background")]"
    }

    static func describe(_ error: any Error) -> String {
        if !(type(of: error) is NSError.Type), let described = error as? any CustomStringConvertible { return described.description }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
    }
}
