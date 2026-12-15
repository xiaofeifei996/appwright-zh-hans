import Foundation

/// One app as the Open App intent sees it.
public struct BuiltApp: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let icon: AppIcon

    public init(id: UUID, name: String, icon: AppIcon) {
        self.id = id
        self.name = name
        self.icon = icon
    }
}

/// The projects the Open App intent can offer: every project, whether or not it has been built (opening a build-less
/// one says so). Read from the store on each call, so a deleted project stops resolving at once.
public struct BuiltAppCatalog: Sendable {
    private let store: ProjectStore

    public init(store: ProjectStore) { self.store = store }

    /// Most recently launched first, then by name.
    public func suggested() -> [BuiltApp] {
        store.list().projects
            .map { (project: $0, launched: store.lastLaunch($0.id) ?? .distantPast) }
            .sorted {
                if $0.launched != $1.launched { return $0.launched > $1.launched }
                let byName = $0.project.name.localizedCaseInsensitiveCompare($1.project.name)
                return byName != .orderedSame ? byName == .orderedAscending : $0.project.id.uuidString < $1.project.id.uuidString
            }
            .map { Self.app($0.project) }
    }

    public func search(_ text: String) -> [BuiltApp] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return suggested() }
        return suggested().filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The apps that still exist, in the order asked.
    public func apps(for ids: [UUID]) -> [BuiltApp] { ids.compactMap(app(for:)) }

    public func app(for id: UUID) -> BuiltApp? {
        (try? store.load(id)).map(Self.app)
    }

    private static func app(_ project: Project) -> BuiltApp {
        BuiltApp(id: project.id, name: project.name, icon: project.icon)
    }
}

/// What the Open App intent does when it runs: check the app still exists, then send the same run link a home screen
/// icon would.
@MainActor
public struct OpenBuiltAppAction {
    private let catalog: BuiltAppCatalog
    private let router: RunLinkRouter

    public init(catalog: BuiltAppCatalog, router: RunLinkRouter) {
        self.catalog = catalog
        self.router = router
    }

    public func perform(projectID: UUID) throws {
        guard catalog.app(for: projectID) != nil else { throw RunLinkError.noSuchApp }
        router.handle(RunLink.url(projectID: projectID))
    }
}

/// The saved icon image's file name, `<App Name>.png`, safe to write and to share.
public enum AppIconExport {
    public static let fallbackName = "App Icon"

    public static func fileName(forApp name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = String(name.unicodeScalars.map { scalar -> Character in
            if CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) { return " " }
            return forbidden.contains(scalar) ? "-" : Character(scalar)
        })
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        let hasContent = trimmed.contains { $0 != "-" && $0 != "." && !$0.isWhitespace }
        return (hasContent ? trimmed : fallbackName) + ".png"
    }
}
