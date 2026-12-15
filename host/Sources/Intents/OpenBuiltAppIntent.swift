import AppIntents
import EditRunKit
import Foundation

/// A project, as Shortcuts, Spotlight and Siri see it. Data and rules live in `BuiltAppCatalog`; this is the
/// framework-facing shape.
struct AppProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "App")
    static let defaultQuery = AppProjectQuery()

    let id: UUID
    let name: String
    let symbol: String

    init(_ app: BuiltApp) {
        id = app.id
        name = app.name
        symbol = app.icon.symbol
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: symbol))
    }
}

struct AppProjectQuery: EntityStringQuery {
    @Dependency private var catalog: BuiltAppCatalog

    func entities(for identifiers: [UUID]) async throws -> [AppProjectEntity] {
        catalog.apps(for: identifiers).map(AppProjectEntity.init)
    }

    func suggestedEntities() async throws -> [AppProjectEntity] {
        catalog.suggested().map(AppProjectEntity.init)
    }

    func entities(matching string: String) async throws -> [AppProjectEntity] {
        catalog.search(string).map(AppProjectEntity.init)
    }
}

/// "Open App": the action the Add to Home Screen guide has people put in a shortcut. It sends the same run link a
/// URL would, so launching, the missing-build notice and the cold-start wait are all in one place.
struct OpenBuiltAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open App"
    static let description = IntentDescription("Opens an app you built in Appwright.")
    static let openAppWhenRun = true

    @Parameter(title: "App") var app: AppProjectEntity

    @Dependency private var catalog: BuiltAppCatalog
    @Dependency private var runLinks: RunLinkRouter

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$app)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try OpenBuiltAppAction(catalog: catalog, router: runLinks).perform(projectID: app.id)
        return .result()
    }
}

struct AppwrightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenBuiltAppIntent(), phrases: ["Open \(\.$app) in \(.applicationName)"],
                    shortTitle: "Open App", systemImageName: "square.grid.2x2")
    }
}

/// What the intents read at run time. Registered at launch, before any intent can run, so tests and scenes can give
/// them a different store.
enum AppIntentDependencies {
    @MainActor
    static func register(runLinks: RunLinkRouter, store: ProjectStore) {
        let catalog = BuiltAppCatalog(store: store)
        AppDependencyManager.shared.add(dependency: runLinks)
        AppDependencyManager.shared.add(dependency: catalog)
    }
}
