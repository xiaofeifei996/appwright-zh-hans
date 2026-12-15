import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectBuildSettingsStoreTests {
    private func makeStore() -> (ProjectStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuildSettingsStoreTests-\(UUID().uuidString)")
        return (ProjectStore(root: root, makeUUID: { UUID() }, now: { Date(timeIntervalSince1970: 1_000) }), root)
    }

    private func manifestURL(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathComponent("project.json")
    }

    @Test func settingsPersistAcrossLoad() throws {
        let (store, _) = makeStore()
        let project = try store.create(name: "Tuner")
        let settings = BuildSettings(swiftMode: .six, optimization: .release, customFlags: ["SHOW_X"])
        let saved = try store.setBuildSettings(project.id, settings)
        #expect(saved.build == settings)
        #expect(try store.load(project.id).build == settings)
    }

    @Test func otherFieldsArePreserved() throws {
        let (store, _) = makeStore()
        let created = try store.create(name: "Tuner")
        _ = try store.approveDomain("a.com", in: created.id)
        try store.setBuildSettings(created.id, BuildSettings(optimization: .release))
        let loaded = try store.load(created.id)
        #expect(loaded.allowedDomains == ["a.com"])
        #expect(loaded.name == created.name && loaded.fileOrder == created.fileOrder && loaded.icon == created.icon)
    }

    @Test func aManifestWithoutBuildLoadsAndIsRewrittenOnlyWhenASettingChanges() throws {
        let (store, root) = makeStore()
        let project = try store.create(name: "Old")
        // Strip `build` to look like a manifest from before this feature.
        let url = manifestURL(root, project.id)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json.removeValue(forKey: "build")
        let legacy = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        try legacy.write(to: url)

        #expect(try store.load(project.id).build == .default)
        #expect(try Data(contentsOf: url) == legacy)

        try store.setBuildSettings(project.id, BuildSettings.default)
        #expect(try Data(contentsOf: url) == legacy)

        try store.setBuildSettings(project.id, BuildSettings(swiftMode: .six))
        #expect(try String(contentsOf: url, encoding: .utf8).contains("\"swiftMode\""))
    }

    @Test func changingSettingsNotifiesAndUnchangedSettingsDoNot() throws {
        final class Counter: @unchecked Sendable { var n = 0 }
        let counter = Counter()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuildSettingsStoreTests-\(UUID().uuidString)")
        let store = ProjectStore(root: root, didChangeProjects: { counter.n += 1 })
        let project = try store.create(name: "Tuner")
        let before = counter.n
        try store.setBuildSettings(project.id, .default)
        #expect(counter.n == before)
        try store.setBuildSettings(project.id, BuildSettings(optimization: .release))
        #expect(counter.n == before + 1)
    }

    @Test func aNewProjectSnapshotsTheDefaultSDKAtCreation() throws {
        let version = SDKVersionBox("27.3")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SDKSnapshot-\(UUID().uuidString)")
        let store = ProjectStore(root: root, defaultSDKVersion: { version.value })

        let first = try store.create(name: "First")
        version.value = "27.4"
        let second = try store.create(name: "Second")

        #expect(first.build.sdkVersion == "27.3")
        #expect(second.build.sdkVersion == "27.4")
        #expect(try store.load(first.id).build.sdkVersion == "27.3", "changing the default leaves existing projects alone")
    }

    @Test func withoutAnInjectedDefaultANewProjectGetsTheLegacySDK() throws {
        let (store, _) = makeStore()
        #expect(try store.create(name: "Plain").build.sdkVersion == BuildSettings.legacySDKVersion)
    }

    @Test func projectsUsingAnSDKReturnsExactlyTheMatches() throws {
        let (store, _) = makeStore()
        let a = try store.create(name: "A"), b = try store.create(name: "B"), c = try store.create(name: "C")
        try store.setBuildSettings(b.id, b.build.withSDKVersion("27.3"))
        try store.setBuildSettings(c.id, c.build.withSDKVersion("27.3"))
        #expect(Set(store.projects(usingSDK: "27.3").map(\.id)) == [b.id, c.id])
        #expect(store.projects(usingSDK: "27.2").map(\.id) == [a.id])
        #expect(store.projects(usingSDK: "26.0").isEmpty)
    }
}

private final class SDKVersionBox: @unchecked Sendable {
    var value: String
    init(_ value: String) { self.value = value }
}
