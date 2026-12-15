import Testing
import Foundation
@testable import EditRunKit

@Suite struct GuestBundleLocalizationTests {
    private func catalog(source: String = "en", languages: [String] = ["en", "fr"], plural: Bool = false) -> Data {
        let localizations = languages.map { language -> String in
            let value = language == "fr" ? "Bonjour" : "Hello"
            let body = plural
                ? #"{"variations":{"plural":{"one":{"stringUnit":{"value":"%lld item"}},"other":{"stringUnit":{"value":"%lld items"}}}}}"#
                : #"{"stringUnit":{"state":"translated","value":"\#(value)"}}"#
            return #""\#(language)": \#(body)"#
        }.joined(separator: ",")
        return Data(#"{"sourceLanguage":"\#(source)","strings":{"greeting":{"localizations":{\#(localizations)}}},"version":"1.0"}"#.utf8)
    }

    private func assemble(_ assets: [String: Data], plist: [String: Any] = ["CFBundleIdentifier": "x.y", "CFBundleExecutable": "Guest"])
        throws -> (app: URL, info: [String: Any]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalizationAssembly-\(UUID().uuidString)")
        let root = dir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let exe = dir.appendingPathComponent("out")
        try Data("EXE".utf8).write(to: exe)
        let items = try assets.keys.sorted().map { path -> (path: String, url: URL) in
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try assets[path]!.write(to: url)
            return (path, url)
        }
        let app = dir.appendingPathComponent("Guest.app")
        try GuestBundleAssembler.assemble(executable: exe, executableName: "Guest", infoPlist: plist, assets: items, into: app)
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")),
                                                              options: [], format: nil) as? [String: Any]
        return (app, try #require(info))
    }

    private func exists(_ app: URL, _ path: String) -> Bool { FileManager.default.fileExists(atPath: app.appendingPathComponent(path).path) }

    @Test func catalogCompiledBesideItsFolder() throws {
        let (app, _) = try assemble(["Localizable.xcstrings": catalog(), "Menus/Menu.xcstrings": catalog(languages: ["fr"], plural: true)])
        #expect(exists(app, "en.lproj/Localizable.strings") && exists(app, "fr.lproj/Localizable.strings"))
        #expect(!exists(app, "en.lproj/Localizable.stringsdict"), "no plurals, no stringsdict")
        #expect(exists(app, "Menus/fr.lproj/Menu.strings") && exists(app, "Menus/fr.lproj/Menu.stringsdict"))
        let table = try NSDictionary(contentsOf: app.appendingPathComponent("fr.lproj/Localizable.strings"), error: ())
        #expect(table as? [String: String] == ["greeting": "Bonjour"])
    }

    @Test func catalogNotCopied() throws {
        let (app, _) = try assemble(["Localizable.xcstrings": catalog(), "Menus/Menu.xcstrings": catalog()])
        #expect(!exists(app, "Localizable.xcstrings") && !exists(app, "Menus/Menu.xcstrings"))
    }

    @Test func handWrittenLprojCopied() throws {
        let strings = Data("\"a\" = \"b\";\n".utf8)
        let (app, info) = try assemble(["de.lproj/Localizable.strings": strings, "de.lproj/Localizable.stringsdict": Data("<plist/>".utf8)])
        #expect(try Data(contentsOf: app.appendingPathComponent("de.lproj/Localizable.strings")) == strings)
        #expect(exists(app, "de.lproj/Localizable.stringsdict"))
        #expect(info["CFBundleLocalizations"] as? [String] == ["de"])
    }

    @Test func developmentRegionFromSourceLanguage() throws {
        let (_, info) = try assemble(["Localizable.xcstrings": catalog(source: "fr", languages: ["fr", "en"])])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "fr")
    }

    @Test func rootLocalizableCatalogWinsOverFolderCatalogs() throws {
        let (_, info) = try assemble(["Aaa/Localizable.xcstrings": catalog(source: "de", languages: ["de"]),
                                      "Localizable.xcstrings": catalog(source: "fr", languages: ["fr"])])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "fr")
    }

    @Test func firstLocalizableCatalogInPathOrderWhenThereIsNoRootOne() throws {
        let (_, info) = try assemble(["Zed/Localizable.xcstrings": catalog(source: "ja", languages: ["ja"]),
                                      "Aaa/Localizable.xcstrings": catalog(source: "de", languages: ["de"]),
                                      "Other.xcstrings": catalog(source: "es", languages: ["es"])])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "de")
    }

    @Test func developmentRegionDefaultsToEn() throws {
        let (_, info) = try assemble(["Other.xcstrings": catalog(source: "es", languages: ["es"]), "data.json": Data("{}".utf8)])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en", "only Localizable.xcstrings sets the region")
    }

    @Test func aRegionTheCallerSetIsKept() throws {
        let (_, info) = try assemble(["Localizable.xcstrings": catalog(source: "fr", languages: ["fr"])],
                                     plist: ["CFBundleIdentifier": "x.y", "CFBundleExecutable": "Guest", "CFBundleDevelopmentRegion": "de"])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "de")
    }

    @Test func localizationsListEveryLproj() throws {
        let (_, info) = try assemble(["Localizable.xcstrings": catalog(languages: ["fr", "en", "pt-BR"]),
                                      "Menus/Menu.xcstrings": catalog(languages: ["fr", "ja"]),
                                      "de.lproj/Extra.strings": Data("\"a\" = \"b\";".utf8),
                                      "Base.lproj/Main.strings": Data("\"a\" = \"b\";".utf8)])
        #expect(info["CFBundleLocalizations"] as? [String] == ["de", "en", "fr", "ja", "pt-BR"], "sorted, deduplicated, Base is not a language")
    }

    @Test func noLprojLeavesTheLocalizationsKeyOut() throws {
        let (_, info) = try assemble(["data.json": Data("{}".utf8)])
        #expect(info["CFBundleLocalizations"] == nil)
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    }

    @Test func packageBundlesDoNotCountAsAppLanguages() throws {
        // Assets can't be named `*.bundle`; package bundles arrive later, so lay one out by hand.
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("Languages-\(UUID().uuidString)/Guest.app")
        for path in ["en.lproj", "Sounds/ja.lproj", "Base.lproj", "Kit_Kit.bundle/fr.lproj", "Kit_Kit.bundle/Nested/de.lproj"] {
            try FileManager.default.createDirectory(at: app.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: app.appendingPathComponent("fr.lproj-not-a-folder"))
        #expect(GuestBundleLocalization.languages(in: app) == ["en", "ja"])
    }

    @Test func compiledOutputClashFails() throws {
        let error = #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(["Localizable.xcstrings": catalog(), "fr.lproj/Localizable.strings": Data("\"a\" = \"b\";".utf8)])
        }
        #expect(error == .compiledOutputClash(catalog: "Localizable.xcstrings", output: "fr.lproj/Localizable.strings",
                                              existing: "fr.lproj/Localizable.strings"))
        let message = error?.errorDescription ?? ""
        #expect(message.contains("Localizable.xcstrings") && message.contains("fr.lproj/Localizable.strings"))
    }

    @Test func clashIsCaseInsensitive() {
        let error = #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(["Localizable.xcstrings": catalog(), "FR.lproj/localizable.strings": Data("x".utf8)])
        }
        guard case .compiledOutputClash(_, _, let existing)? = error else { Issue.record("expected a clash, got \(String(describing: error))"); return }
        #expect(existing == "FR.lproj/localizable.strings")
    }

    @Test func aBadCatalogFailsTheAssemblyAndKeepsTheOldBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalizationKeep-\(UUID().uuidString)")
        let root = dir.appendingPathComponent("Assets")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let exe = dir.appendingPathComponent("out"); try Data("EXE".utf8).write(to: exe)
        let app = dir.appendingPathComponent("Guest.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: app.appendingPathComponent("old.txt"))
        let bad = root.appendingPathComponent("Localizable.xcstrings"); try Data("{".utf8).write(to: bad)
        let error = #expect(throws: GuestBundleAssembler.Failure.self) {
            try GuestBundleAssembler.assemble(executable: exe, executableName: "Guest", infoPlist: [:],
                                              assets: [("Localizable.xcstrings", bad)], into: app)
        }
        guard case .catalog(let inner)? = error else { Issue.record("expected a catalog failure, got \(String(describing: error))"); return }
        #expect(inner.file == "Localizable.xcstrings")
        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("old.txt").path))
    }
}
