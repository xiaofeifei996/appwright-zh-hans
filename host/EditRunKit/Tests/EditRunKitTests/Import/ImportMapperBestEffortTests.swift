import Testing
import Foundation
@testable import EditRunKit

@Suite struct ImportMapperBestEffortTests {
    private let app = "import SwiftUI\n@main\nstruct MyApp: App {}"

    @Test func aSwiftPMRepoFlattensSourcesAndSkipsTests() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "Package.swift": "// swift-tools-version: 5.9",
            "Sources/App/App.swift": app,
            "Sources/App/Row.swift": "struct Row {}",
            "Sources/App/Views/Row.swift": "struct ViewRow {}",
            "Sources/Other/Views/Row.swift": "struct OtherRow {}",
            "Tests/AppTests/AppTests.swift": "import XCTest",
            "Sources/AppTests/Helper.swift": "",
            ".build/debug/x.swift": "",
        ]), name: "Repo")
        let plan = mapping.plan
        #expect(plan.shape == .bestEffort)
        #expect(plan.sources == [
            .init(name: "App.swift", path: "Sources/App/App.swift"),
            .init(name: "Row.swift", path: "Sources/App/Row.swift"),
            .init(name: "Views_Row.swift", path: "Sources/App/Views/Row.swift"),
            .init(name: "Views_Row_2.swift", path: "Sources/Other/Views/Row.swift"),
        ])
        #expect(mapping.report.renames == [
            .init(from: "Sources/App/Views/Row.swift", to: "Views_Row.swift"),
            .init(from: "Sources/Other/Views/Row.swift", to: "Views_Row_2.swift"),
        ])
        #expect(mapping.report.sourceCount == 4)
        #expect(!mapping.report.warnings.contains(.noEntryPoint))
    }

    @Test func aBestEffortImportIsANewProjectSoItTakesTheInjectedDefaultSDK() throws {
        let tree = TreeFixture.tree(["App.swift": app])
        #expect(try TreeFixture.map(tree, defaultSDKVersion: "27.3").plan.build.sdkVersion == "27.3")
        #expect(try TreeFixture.map(tree).plan.build.sdkVersion == BuildSettings.legacySDKVersion)
    }

    @Test func collisionsIgnoreCase() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["A/main.swift": "", "B/Main.swift": ""]))
        #expect(mapping.plan.sources.map(\.name) == ["main.swift", "B_Main.swift"])
    }

    @Test func aSwiftFileThatIsNotUTF8IsSkippedAndReported() throws {
        let tree = ImportTree.memory(["A/App.swift": Data(app.utf8), "A/Bad.swift": Data([0x73, 0xFF, 0xFE, 0x0A])])
        let mapping = try TreeFixture.map(tree)
        #expect(mapping.plan.sources.map(\.name) == ["App.swift"])
        #expect(mapping.report.skips == [.init(path: "A/Bad.swift", reason: .invalidContents)])
    }

    @Test func swiftFilesInsideOpaqueFoldersAreSkippedNotImported() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "Sources/App/App.swift": app,
            "Sources/App/App.docc/Resources/Snippet.swift": "struct S {}",
            "Vendor/Kit.framework/Headers/Kit.swift": "",
            "Res/Thing.bundle/Code.swift": "",
        ]))
        #expect(mapping.plan.sources.map(\.name) == ["App.swift"])
        #expect(mapping.report.skippedByKind[.other] == 3)
    }

    @Test(arguments: ["Contests", "Foo.playground", "MyAppTests", "DerivedData"])
    func exclusionsIgnoreTheZipsWrapperFolder(_ wrapper: String) throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["\(wrapper)/App.swift": app, "\(wrapper)/Model.swift": ""]))
        #expect(mapping.plan.sources.map(\.name) == ["App.swift", "Model.swift"])
    }

    @Test func theTestsSuffixIsCaseSensitive() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "Sources/App.swift": app, "Sources/Contests/Draw.swift": "", "Sources/AppTests/T.swift": "", "tests/t.swift": "",
            "Tests/U.swift": "",
        ]))
        #expect(mapping.plan.sources.map(\.name) == ["App.swift", "Draw.swift"])
    }

    @Test func collisionsUseUnicodeCaseFolding() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["A/\u{3C3}.swift": app, "B/\u{3C2}.swift": ""]))
        #expect(mapping.plan.sources.map(\.name) == ["\u{3C3}.swift", "B_\u{3C2}.swift"])
    }

    @Test func anXcodeRepoSkipsProjectFilesAndCountsUnsupportedOnes() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "MyApp.xcodeproj/project.pbxproj": "",
            "MyApp.xcodeproj/project.xcworkspace/contents.xcworkspacedata": "",
            "MyApp/MyAppApp.swift": app,
            "MyApp/ContentView.swift": "",
            "MyApp/Assets.xcassets/Contents.json": "{}",
            "MyApp/Assets.xcassets/AppIcon.appiconset/Contents.json": "{}",
            "MyApp/Base.lproj/Main.storyboard": "",
            "MyApp/Base.lproj/LaunchScreen.xib": "",
            "MyApp/Info.plist": "",
            "MyApp/MyApp.entitlements": "",
            "MyApp/Bridge.h": "",
            "MyApp/Legacy.m": "",
            "MyApp/Makefile": "",
        ]), fallback: "upload")
        #expect(mapping.plan.name == "upload")
        #expect(mapping.plan.sources.map(\.name) == ["ContentView.swift", "MyAppApp.swift"])
        #expect(mapping.plan.assets.isEmpty)
        #expect(mapping.report.skippedByKind == [.assetCatalog: 1, .interfaceBuilder: 2, .infoPlist: 1, .entitlements: 1,
                                                 .nativeCode: 2, .other: 1])
    }

    @Test func noEntryPointIsAWarning() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["Lib/A.swift": "// @main is not here\nstruct A {}"]))
        #expect(mapping.report.warnings.contains(.noEntryPoint))
        #expect(mapping.plan.sources.count == 1)
    }

    @Test func twoEntryPointsAreAConflict() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["A/App.swift": app, "B/main.swift": "print(1)", "C/X.swift": "  @main struct X {}"]))
        #expect(mapping.report.warnings.contains(.multipleEntryPoints(["App.swift", "main.swift", "X.swift"])))
    }

    @Test(arguments: [[String: String](), ["Package.swift": "// swift-tools-version: 5.9", "README.md": "# hi"]])
    func aRepoWithoutSwiftSourcesFails(files: [String: String]) {
        #expect(throws: ImportError.noSwiftSources) { try TreeFixture.map(TreeFixture.tree(files)) }
    }

    @Test func manifestVariantsAndHiddenFoldersAreNotSources() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree([
            "A.swift": app, "Package@swift-5.9.swift": "", ".swiftpm/x.swift": "", "Pods/P/P.swift": "",
            "Carthage/C.swift": "", "DerivedData/D.swift": "", "W.xcworkspace/W.swift": "", "Play.playground/Contents.swift": "",
            "Feature/FeatureTests/T.swift": "",
        ]))
        #expect(mapping.plan.sources.map(\.name) == ["A.swift"])
    }

    @Test func theNamePrefersTheContextThenTheTopFolderThenTheFallback() throws {
        let tree = TreeFixture.tree(["Top/A.swift": app])
        #expect(try TreeFixture.map(tree, name: "Sub").plan.name == "Sub")
        #expect(try TreeFixture.map(tree).plan.name == "Top")
        #expect(try TreeFixture.map(TreeFixture.tree(["A.swift": app]), fallback: "zipname").plan.name == "zipname")
    }

    @Test func aFreshProjectGetsTheBlankTemplatesMetadata() throws {
        let plan = try TreeFixture.map(TreeFixture.tree(["A.swift": app]), name: "R").plan
        #expect(plan.template == .blank && plan.icon == nil && plan.bundleID == nil && plan.build == .default)
        #expect(plan.displayName == "R" && plan.allowedDomains.isEmpty)
    }

    @Test func aProjectJSONThatIsNotAManifestFallsBackToBestEffort() throws {
        let mapping = try TreeFixture.map(TreeFixture.tree(["project.json": #"{"tool":"x"}"#, "Sources/A.swift": app]), name: "Repo")
        #expect(mapping.plan.shape == .bestEffort)
        #expect(mapping.plan.name == "Repo")
    }

    @Test func theOriginComesFromTheContext() throws {
        let origin = ProjectOrigin(repo: "o/r", ref: "main", sha: "abc", subdir: nil)
        let mapping = try ImportMapper.map(TreeFixture.tree(["A.swift": app]),
                                           context: ImportContext(name: "r", fallbackName: "x", origin: origin)).get()
        #expect(mapping.plan.origin == origin)
    }
}

@Suite struct ImportTreeScanTests {
    @Test func scanListsFilesAndRefusesSymlinks() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ImportTreeScanTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("A/B"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("A/B/c.swift"))
        let tree = try ImportTree.scan(directory: dir)
        #expect(tree.files == [ImportTree.File(path: "A/B/c.swift", size: 1)])
        #expect(try tree.read("A/B/c.swift") == Data("x".utf8))
        #expect(throws: (any Error).self) { try tree.read("../../etc/hosts") }
        try fm.createSymbolicLink(at: dir.appendingPathComponent("A/link"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: ImportError.symlink("A/link")) { try ImportTree.scan(directory: dir) }
    }
}
