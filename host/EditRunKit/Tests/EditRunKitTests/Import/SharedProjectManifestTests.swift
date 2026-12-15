import Testing
import Foundation
@testable import EditRunKit

@Suite struct SharedProjectManifestTests {
    private var origin: ProjectOrigin { ProjectOrigin(repo: "octo/cat", ref: "feature/x", sha: String(repeating: "a", count: 40), subdir: "App") }

    private func project(origin: ProjectOrigin? = nil) -> Project {
        var build = BuildSettings.default
        build.customFlags = ["BETA"]
        return Project(id: UUID(), name: "Weather", displayName: "Weather Card", bundleID: "studio.blackpaw.guest.pdeadbeef",
                       fileOrder: ["App.swift", "ContentView.swift"], icon: AppIcon(symbol: "sun.max", tint: .orange),
                       assetOrder: ["logo.png"], allowedDomains: ["api.example.com"], template: .list,
                       build: build, origin: origin)
    }

    @Test func versionTwoEncodesEveryField() throws {
        let manifest = SharedProjectManifest(project: project(origin: origin))
        let data = try JSONEncoder().encode(manifest)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["formatVersion", "name", "icon", "template", "displayName", "bundleID", "build",
                                     "allowedDomains", "fileOrder", "assetOrder", "origin"])
        #expect(object["formatVersion"] as? Int == 2)
        let decoded = try JSONDecoder().decode(SharedProjectManifest.self, from: data)
        #expect(decoded == manifest)
        #expect(decoded.origin == origin)
        #expect(decoded.bundleID == "studio.blackpaw.guest.pdeadbeef")
        #expect(decoded.build?.customFlags == ["BETA"])
    }

    @Test func aProjectWithoutOriginOmitsIt() throws {
        let data = try JSONEncoder().encode(SharedProjectManifest(project: project()))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["origin"] == nil)
    }

    @Test func versionOneDecodesWithDefaults() throws {
        let json = #"{"name":"Old","icon":{"symbol":"star","tint":"red"},"template":"blank"}"#
        let manifest = try JSONDecoder().decode(SharedProjectManifest.self, from: Data(json.utf8))
        #expect(manifest.formatVersion == 1)
        #expect(manifest.name == "Old")
        #expect(manifest.icon == AppIcon(symbol: "star", tint: .red))
        #expect(manifest.template == .blank)
        #expect(manifest.displayName == nil && manifest.bundleID == nil && manifest.build == nil)
        #expect(manifest.allowedDomains == nil && manifest.fileOrder == nil && manifest.assetOrder == nil && manifest.origin == nil)
    }

    @Test func aMissingIconIsDerivedFromTheName() throws {
        let manifest = try JSONDecoder().decode(SharedProjectManifest.self, from: Data(#"{"name":"Bare"}"#.utf8))
        #expect(manifest.icon == .derived(from: "Bare"))
        #expect(manifest.template == nil)
    }

    @Test func unknownKeysAreIgnored() throws {
        let json = #"{"formatVersion":3,"name":"Next","futureField":{"x":1},"fileOrder":["A.swift"]}"#
        let manifest = try JSONDecoder().decode(SharedProjectManifest.self, from: Data(json.utf8))
        #expect(manifest.formatVersion == 3)
        #expect(manifest.fileOrder == ["A.swift"])
    }

    @Test func aProjectWithoutOriginDecodes() throws {
        let data = try JSONEncoder().encode(project())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["origin"] == nil)
        #expect(try JSONDecoder().decode(Project.self, from: data).origin == nil)
    }

    @Test func aProjectRoundTripsWithOrigin() throws {
        let original = project(origin: origin)
        let decoded = try JSONDecoder().decode(Project.self, from: try JSONEncoder().encode(original))
        #expect(decoded == original)
        #expect(decoded.origin?.subdir == "App")
    }

    @Test func oneBadOptionalFieldDoesNotFailTheDecode() throws {
        let json = #"{"name":"S","icon":{"symbol":"x","tint":"plaid"},"template":"spaceship","fileOrder":["A.swift"]}"#
        let manifest = try JSONDecoder().decode(SharedProjectManifest.self, from: Data(json.utf8))
        #expect(manifest.icon == .derived(from: "S") && manifest.template == nil && manifest.fileOrder == ["A.swift"])
        #expect(manifest.droppedFields == ["icon", "template"])
        #expect(manifest.hasManifestMarker)
        #expect(try !JSONDecoder().decode(SharedProjectManifest.self, from: Data(#"{"name":"S"}"#.utf8)).hasManifestMarker)
    }
}
