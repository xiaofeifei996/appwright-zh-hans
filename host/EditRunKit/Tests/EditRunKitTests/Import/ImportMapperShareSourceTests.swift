import Testing
import Foundation
@testable import EditRunKit

@Suite struct ImportMapperShareSourceTests {
    private func v2Project() -> Project {
        var build = BuildSettings.default
        build.customFlags = ["BETA"]
        build.swiftMode = .six
        return Project(id: UUID(), name: "Weather", displayName: "Weather Card", bundleID: "studio.blackpaw.guest.pdeadbeef",
                       fileOrder: ["ContentView.swift", "App.swift"], icon: AppIcon(symbol: "sun.max", tint: .orange),
                       assetOrder: ["b.json", "Sounds/a.json"], allowedDomains: ["api.example.com"], template: .list, build: build)
    }

    private func v2Tree(_ project: Project, extra: [String: Data] = [:]) -> ImportTree {
        var files: [String: Data] = [
            "Weather/project.json": Data(TreeFixture.manifestJSON(SharedProjectManifest(project: project)).utf8),
            "Weather/App.swift": Data("@main struct A: App {}".utf8),
            "Weather/ContentView.swift": Data("struct C {}".utf8),
            "Weather/Assets/b.json": Data("{}".utf8),
            "Weather/Assets/Sounds/a.json": Data("[]".utf8),
            "Weather/Packages.resolved": Data(#"{"version":1,"requirements":[],"pins":[]}"#.utf8),
            "Weather/notes.md": Data("remember".utf8),
        ]
        files.merge(extra) { $1 }
        return .memory(files)
    }

    @Test func aVersionTwoTreeImportsEveryField() throws {
        let project = v2Project()
        let mapping = try TreeFixture.map(v2Tree(project))
        let plan = mapping.plan
        #expect(plan.shape == .shareSource)
        #expect(plan.name == "Weather" && plan.displayName == "Weather Card")
        #expect(plan.bundleID == "studio.blackpaw.guest.pdeadbeef")
        #expect(plan.icon == project.icon && plan.template == .list && plan.build == project.build)
        #expect(plan.allowedDomains == ["api.example.com"])
        #expect(plan.sources.map(\.name) == ["ContentView.swift", "App.swift"])
        #expect(plan.sources.map(\.path) == ["Weather/ContentView.swift", "Weather/App.swift"])
        #expect(plan.assets.map(\.name).sorted() == ["Sounds/a.json", "b.json"])
        #expect(plan.assetOrder == ["b.json", "Sounds/a.json"])
        #expect(plan.packagesResolved == "Weather/Packages.resolved")
        #expect(plan.notes == "Weather/notes.md")
        #expect(plan.packages.isEmpty)
        #expect(mapping.report.isClean)
    }

    @Test func aManifestAtTheRootIsFoundToo() throws {
        let json = #"{"name":"Root","icon":{"symbol":"star","tint":"red"},"template":"blank"}"#
        let mapping = try TreeFixture.map(TreeFixture.tree(["project.json": json, "A.swift": "@main struct A {}"]))
        #expect(mapping.plan.shape == .shareSource)
        #expect(mapping.plan.name == "Root")
    }

    @Test func aVersionOneTreeImportsWithDefaults() throws {
        let json = #"{"name":"Old","icon":{"symbol":"star","tint":"red"},"template":"timer"}"#
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "Old/project.json": json, "Old/B.swift": "struct B {}", "Old/A.swift": "@main struct A {}",
        ]))
        let plan = mapping.plan
        #expect(plan.shape == .shareSource)
        #expect(plan.name == "Old" && plan.displayName == "Old")
        #expect(plan.bundleID == nil && plan.origin == nil)
        #expect(plan.template == .timer && plan.build == .default && plan.allowedDomains.isEmpty)
        #expect(plan.sources.map(\.name) == ["A.swift", "B.swift"])
        #expect(plan.packagesResolved == nil && plan.notes == nil)
        #expect(mapping.report.isClean)
    }

    @Test func sourcesMissingFromFileOrderAreAppendedSorted() throws {
        var project = v2Project()
        project.fileOrder = ["App.swift"]
        let mapping = try TreeFixture.map(v2Tree(project, extra: ["Weather/Zed.swift": Data(), "Weather/Bee.swift": Data()]))
        #expect(mapping.plan.sources.map(\.name) == ["App.swift", "Bee.swift", "ContentView.swift", "Zed.swift"])
    }

    @Test func anInvalidFileNameIsSanitizedAndReported() throws {
        let mapping = try TreeFixture.map(v2Tree(v2Project(), extra: ["Weather/a..b.swift": Data("x".utf8)]))
        let renamed = try #require(mapping.plan.sources.first { $0.path == "Weather/a..b.swift" })
        #expect((try? ProjectStore.validateFileName(renamed.name, existing: [])) != nil)
        #expect(mapping.report.renames == [ImportReport.Rename(from: "Weather/a..b.swift", to: renamed.name)])
        #expect(!mapping.report.isClean)
    }

    @Test func anInvalidAssetPathMovesToTheTopAndIsReported() throws {
        let mapping = try TreeFixture.map(v2Tree(v2Project(), extra: ["Weather/Assets/a/b/c/d/e.json": Data("{}".utf8)]))
        #expect(mapping.plan.assets.contains(ImportPlan.File(name: "e.json", path: "Weather/Assets/a/b/c/d/e.json")))
        #expect(mapping.report.renames == [ImportReport.Rename(from: "Weather/Assets/a/b/c/d/e.json", to: "e.json")])
    }

    @Test(arguments: ["27.3", "28", "27.2.1"])
    func anSDKVersionOfTheRightShapeIsKeptEvenWhenNothingInstalledMatchesIt(_ version: String) throws {
        var project = v2Project()
        project.build.sdkVersion = version
        let mapping = try TreeFixture.map(v2Tree(project), defaultSDKVersion: "27.9")
        #expect(mapping.plan.build.sdkVersion == version)
        #expect(!mapping.report.warnings.contains { if case .invalidSDKVersionReplaced = $0 { true } else { false } })
    }

    @Test(arguments: ["27.2.1.4", "x", "", "../", "27.", ".2", "27.2\n", "２７"])
    func anSDKVersionOfTheWrongShapeBecomesTheDefaultAndIsReported(_ version: String) throws {
        var project = v2Project()
        project.build.sdkVersion = version
        let mapping = try TreeFixture.map(v2Tree(project), defaultSDKVersion: "27.9")
        #expect(mapping.plan.build.sdkVersion == "27.9")
        #expect(mapping.report.warnings.contains(.invalidSDKVersionReplaced(version, with: "27.9")))
    }

    @Test func aHostileManifestCannotSmuggleBadSettings() throws {
        var project = v2Project()
        project.allowedDomains = ["api.example.com", "not a domain/../x"]
        project.build.customFlags = ["OK", "-load-plugin x"]
        let mapping = try TreeFixture.map(v2Tree(project))
        #expect(mapping.plan.allowedDomains == ["api.example.com"])
        #expect(mapping.plan.build.customFlags == ["OK"])
        #expect(mapping.report.warnings.contains(.invalidDomainsDropped(["not a domain/../x"])))
        #expect(mapping.report.warnings.contains(.invalidFlagsDropped(["-load-plugin x"])))
    }

    @Test func anAssetWithAnOverlongOrUnsupportedExtensionIsSkipped() throws {
        let long = "Weather/Assets/x." + String(repeating: "a", count: 70)
        let mapping = try TreeFixture.map(v2Tree(v2Project(), extra: [long: Data("x".utf8), "Weather/Assets/run.exe": Data("x".utf8)]))
        #expect(!mapping.plan.assets.contains { $0.path == long || $0.path == "Weather/Assets/run.exe" })
        #expect(mapping.report.skips.contains(.init(path: long, reason: .invalidName)))
        #expect(mapping.report.skips.contains(.init(path: "Weather/Assets/run.exe", reason: .invalidName)))
    }

    @Test func aSourceThatIsNotUTF8IsSkippedAndReported() throws {
        let mapping = try TreeFixture.map(v2Tree(v2Project(), extra: ["Weather/Bad.swift": Data([0xC3, 0x28])]))
        #expect(!mapping.plan.sources.contains { $0.name == "Bad.swift" })
        #expect(mapping.report.skips.contains(.init(path: "Weather/Bad.swift", reason: .invalidContents)))
    }

    @Test func aProjectJSONWithOnlyANameIsNotAManifest() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["Tool/project.json": #"{"name":"tool"}"#, "Tool/A.swift": "@main struct A {}"]))
        #expect(mapping.plan.shape == .bestEffort)
        #expect(mapping.plan.name == "Tool")
    }

    @Test func anUndecodableOptionalFieldIsDroppedAndReported() throws {
        let json = #"{"formatVersion":2,"name":"S","template":"spaceship","build":{"swiftMode":9},"allowedDomains":["a.example.com"]}"#
        let mapping = try TreeFixture.map(TreeFixture.tree(["S/project.json": json, "S/A.swift": "@main struct A {}"]))
        #expect(mapping.plan.shape == .shareSource)
        #expect(mapping.plan.template == nil && mapping.plan.build == .default)
        #expect(mapping.plan.allowedDomains == ["a.example.com"])
        #expect(mapping.report.warnings.contains(.manifestFieldIgnored("template")))
        #expect(mapping.report.warnings.contains(.manifestFieldIgnored("build")))
    }
}
