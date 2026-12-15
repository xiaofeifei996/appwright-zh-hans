import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite struct BuiltAppCatalogTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuiltAppCatalogTests-\(UUID().uuidString)")
    private let clock = Clock()

    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000)
        func tick() -> Date { now.addTimeInterval(60); return now }
    }

    private var store: ProjectStore { ProjectStore(root: root, now: { [clock] in clock.now }) }

    @Test func listsEveryProjectAsAnApp() throws {
        let a = try store.create(name: "Alpha")
        let b = try store.create(name: "Beta")
        let catalog = BuiltAppCatalog(store: store)
        #expect(Set(catalog.suggested().map(\.id)) == [a.id, b.id])
        #expect(catalog.suggested().first { $0.id == a.id }?.name == "Alpha")
        #expect(catalog.suggested().first { $0.id == a.id }?.icon == a.icon)
    }

    @Test func suggestionsListTheMostRecentlyLaunchedFirstThenByName() throws {
        let a = try store.create(name: "Alpha")
        let b = try store.create(name: "Beta")
        let c = try store.create(name: "Carrot")
        try store.saveLastLaunch(c.id, at: Date(timeIntervalSince1970: 5_000))
        try store.saveLastLaunch(b.id, at: Date(timeIntervalSince1970: 9_000))
        #expect(BuiltAppCatalog(store: store).suggested().map(\.id) == [b.id, c.id, a.id])
    }

    @Test func searchMatchesNamesIgnoringCaseAndDiacritics() throws {
        _ = try store.create(name: "Café Timer")
        let b = try store.create(name: "Budget")
        let catalog = BuiltAppCatalog(store: store)
        #expect(catalog.search("CAFE").map(\.name) == ["Café Timer"])
        #expect(catalog.search("bud").map(\.id) == [b.id])
        #expect(catalog.search("zzz").isEmpty)
    }

    @Test func searchResultsKeepTheMostRecentFirstOrder() throws {
        let a = try store.create(name: "Timer A")
        let b = try store.create(name: "Timer B")
        _ = try store.create(name: "Other")
        try store.saveLastLaunch(b.id, at: Date(timeIntervalSince1970: 9_000))
        #expect(BuiltAppCatalog(store: store).search("timer").map(\.id) == [b.id, a.id])
    }

    @Test func aBlankSearchListsEverything() throws {
        _ = try store.create(name: "Alpha")
        _ = try store.create(name: "Beta")
        #expect(BuiltAppCatalog(store: store).search("  ").count == 2)
    }

    @Test func entitiesResolveByIDAndADeletedProjectDoesNotResolve() throws {
        let a = try store.create(name: "Alpha")
        let b = try store.create(name: "Beta")
        let catalog = BuiltAppCatalog(store: store)
        #expect(catalog.apps(for: [a.id, b.id]).map(\.id) == [a.id, b.id])
        try store.delete(a.id)
        #expect(catalog.apps(for: [a.id, b.id, UUID()]).map(\.id) == [b.id])
        #expect(catalog.app(for: a.id) == nil)
    }
}

@MainActor @Suite struct OpenBuiltAppActionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenBuiltAppActionTests-\(UUID().uuidString)")

    @Test func performHandsTheRunLinkToTheRouter() throws {
        let store = ProjectStore(root: root)
        let project = try store.create(name: "Alpha")
        let router = RunLinkRouter()
        var delivered: [UUID] = []
        router.attach { delivered.append($0) }
        try OpenBuiltAppAction(catalog: BuiltAppCatalog(store: store), router: router).perform(projectID: project.id)
        #expect(delivered == [project.id])
    }

    @Test func aDeletedAppFailsWithAMessageAndNothingIsSent() throws {
        let store = ProjectStore(root: root)
        let project = try store.create(name: "Alpha")
        try store.delete(project.id)
        let router = RunLinkRouter()
        var delivered: [UUID] = []
        router.attach { delivered.append($0) }
        let action = OpenBuiltAppAction(catalog: BuiltAppCatalog(store: store), router: router)
        #expect(throws: RunLinkError.noSuchApp) { try action.perform(projectID: project.id) }
        #expect(delivered.isEmpty)
        #expect(RunLinkError.noSuchApp.localizedDescription == "That app no longer exists.")
    }
}

@Suite struct AppIconExportTests {
    @Test func theFileIsNamedAfterTheApp() {
        #expect(AppIconExport.fileName(forApp: "Sketch Pad") == "Sketch Pad.png")
    }

    @Test(arguments: [("a/b", "a-b.png"), ("a:b", "a-b.png"), ("  Pad  ", "Pad.png"), ("", "App Icon.png"),
                      ("../..", "App Icon.png"), ("x\nline", "x line.png")])
    func unsafeCharactersAreReplacedSoTheNameIsAValidFile(name: String, expected: String) {
        #expect(AppIconExport.fileName(forApp: name) == expected)
    }
}
