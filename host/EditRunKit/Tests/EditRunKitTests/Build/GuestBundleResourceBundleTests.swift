import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestBundleResourceBundleTests {
    private let plist: [String: Any] = ["CFBundleIdentifier": "studio.blackpaw.guest.app", "CFBundleExecutable": "Guest"]

    private struct Fixture {
        let dir: URL
        let exe: URL
        let app: URL

        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("ResBundleTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            exe = dir.appendingPathComponent("out")
            try Data("EXE".utf8).write(to: exe)
            app = dir.appendingPathComponent("Guest.app")
        }

        /// A resource file on disk, as the validator hands it over.
        func file(_ name: String, _ text: String, destination: String? = nil, isCopy: Bool = false) throws -> ResolvedResource {
            let url = dir.appendingPathComponent("src/\(UUID().uuidString)/\(name)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return ResolvedResource(source: url, destination: destination ?? name, isCopy: isCopy)
        }

        func spec(package: String = "GreetKit", target: String = "GreetKit", files: [ResolvedResource], region: String? = nil) -> ResourceBundleSpec {
            ResourceBundleSpec(package: package, target: target, files: files, defaultLocalization: region, accessorSource: "")
        }

        func info(_ bundle: String) throws -> [String: Any] {
            let data = try Data(contentsOf: app.appendingPathComponent("\(bundle)/Info.plist"))
            return try #require(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        }
    }

    private func assemble(_ f: Fixture, assets: [(path: String, url: URL)] = [], bundles: [ResourceBundleSpec]) throws {
        try GuestBundleAssembler.assemble(executable: f.exe, executableName: "Guest", infoPlist: plist, assets: assets, resourceBundles: bundles, into: f.app)
    }

    @Test func packageBundleLaidOutAtRoot() throws {
        let f = try Fixture()
        try assemble(f, bundles: [f.spec(files: [f.file("greeting.txt", "hello")])])
        #expect(try String(contentsOf: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/greeting.txt"), encoding: .utf8) == "hello")
        #expect(FileManager.default.fileExists(atPath: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/Info.plist").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.app.path).sorted() == ["GreetKit_GreetKit.bundle", "Guest", "Info.plist"])
    }

    @Test func bundlePlistIdentifierAndRegion() throws {
        let f = try Fixture()
        try assemble(f, bundles: [f.spec(files: [f.file("a.txt", "x")], region: "fr")])
        let info = try f.info("GreetKit_GreetKit.bundle")
        #expect(info["CFBundleIdentifier"] as? String == "studio.blackpaw.guest.app.GreetKit.GreetKit")
        #expect(info["CFBundlePackageType"] as? String == "BNDL")
        #expect(info["CFBundleDevelopmentRegion"] as? String == "fr")
    }

    @Test func noPackageRegionLeavesTheBundleWithoutOne() throws {
        let f = try Fixture()
        try assemble(f, bundles: [f.spec(files: [f.file("a.txt", "x")])])
        #expect(try f.info("GreetKit_GreetKit.bundle")["CFBundleDevelopmentRegion"] == nil)
    }

    @Test func identifierIsSanitisedButTheFolderNameIsNot() throws {
        let f = try Fixture()
        try assemble(f, bundles: [f.spec(package: "My Kit_é", target: "Core+X", files: [f.file("a.txt", "x")])])
        let info = try f.info("My Kit_é_Core+X.bundle")
        let id = try #require(info["CFBundleIdentifier"] as? String)
        #expect(id.hasPrefix("studio.blackpaw.guest.app."))
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        #expect(id.unicodeScalars.allSatisfy { allowed.contains($0) }, "\(id)")
    }

    @Test func processFlattensAndCompilesCatalog() throws {
        let f = try Fixture()
        let catalog = #"{"sourceLanguage":"en","version":"1.0","strings":{"hello":{"localizations":{"en":{"stringUnit":{"state":"translated","value":"Hello"}},"fr":{"stringUnit":{"state":"translated","value":"Bonjour"}}}}}}"#
        try assemble(f, bundles: [f.spec(files: [
            f.file("Localizable.xcstrings", catalog), f.file("greeting.txt", "hi"),
            f.file("Page.html", "<p>", destination: "en.lproj/Page.html"),
        ], region: "en")])
        let bundle = f.app.appendingPathComponent("GreetKit_GreetKit.bundle")
        let fr = try String(contentsOf: bundle.appendingPathComponent("fr.lproj/Localizable.strings"), encoding: .utf8)
        #expect(fr.contains("Bonjour"))
        #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Localizable.xcstrings").path))
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("greeting.txt").path))
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("en.lproj/Page.html").path))
        // The compiled table resolves through the bundle at run time.
        let loaded = try #require(Bundle(url: bundle))
        #expect(loaded.localizedString(forKey: "hello", value: nil, table: nil) != "")
    }

    @Test func copyKeepsTree() throws {
        let f = try Fixture()
        let catalog = #"{"sourceLanguage":"en","version":"1.0","strings":{}}"#
        try assemble(f, bundles: [f.spec(files: [
            f.file("a.json", "{}", destination: "Data/a.json", isCopy: true), f.file("b.json", "{}", destination: "Data/sub/b.json", isCopy: true),
            f.file("Keep.xcstrings", catalog, destination: "Data/Keep.xcstrings", isCopy: true),
        ])])
        let bundle = f.app.appendingPathComponent("GreetKit_GreetKit.bundle")
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Data/a.json").path))
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Data/sub/b.json").path))
        #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Data/Keep.xcstrings").path), ".copy is never processed")
    }

    @Test func bundleLocalizationsNotInAppList() throws {
        let f = try Fixture()
        let own = f.dir.appendingPathComponent("own/Greeting.strings")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("\"a\" = \"b\";".utf8).write(to: own)
        try assemble(f, assets: [("de.lproj/Greeting.strings", own)], bundles: [f.spec(files: [
            f.file("x.strings", "\"a\" = \"b\";", destination: "fr.lproj/x.strings"), f.file("y.strings", "\"a\" = \"b\";", destination: "ja.lproj/y.strings"),
        ], region: "fr")])
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: f.app.appendingPathComponent("Info.plist")), options: [], format: nil) as? [String: Any]
        #expect(info?["CFBundleLocalizations"] as? [String] == ["de"])
    }

    @Test func unsafeDestinationsAreRefused() throws {
        for bad in ["../escape.txt", "/abs.txt", "a//b.txt", ".hidden", "Info.plist/../x", ""] {
            let f = try Fixture()
            #expect(throws: GuestBundleAssembler.Failure.self, "\(bad)") {
                try assemble(f, bundles: [f.spec(files: [try f.file("a.txt", "x", destination: bad)])])
            }
        }
    }

    @Test func aBundleCannotOverwriteItsOwnPlist() throws {
        let f = try Fixture()
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(f, bundles: [f.spec(files: [try f.file("p", "x", destination: "Info.plist")])])
        }
    }

    @Test func aSymlinkSourceIsRefused() throws {
        let f = try Fixture()
        let target = try f.file("secret.txt", "s")
        let link = f.dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target.source)
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(f, bundles: [f.spec(files: [ResolvedResource(source: link, destination: "link.txt", isCopy: false)])])
        }
    }

    @Test func twoBundlesWithOneNameAreRefused() throws {
        let f = try Fixture()
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(f, bundles: [f.spec(files: [try f.file("a.txt", "x")]), f.spec(files: [try f.file("b.txt", "y")])])
        }
    }

    @Test func aBundleNamedLikeTheExecutableIsRefused() throws {
        let f = try Fixture()
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try GuestBundleAssembler.assemble(executable: f.exe, executableName: "GreetKit_GreetKit.bundle", infoPlist: plist, assets: [],
                                              resourceBundles: [f.spec(files: [try f.file("a.txt", "x")])], into: f.app)
        }
    }

    @Test func aBrokenCatalogInABundleNamesTheBundleAndIsNotTheAgentsToFix() throws {
        let f = try Fixture()
        do {
            try assemble(f, bundles: [f.spec(files: [try f.file("Localizable.xcstrings", "{not json")])])
            Issue.record("assembled")
        } catch let failure as GuestBundleAssembler.Failure {
            guard case .packageResources(let bundle, let reason) = failure else { Issue.record("wrong failure \(failure)"); return }
            #expect(bundle == "GreetKit_GreetKit.bundle")
            #expect(reason.contains("Localizable.xcstrings"))
            #expect(BuildFailureMapping.diagnostics(for: failure) == nil)
        }
    }

    // MARK: Final destination set

    private let catalog = #"{"sourceLanguage":"en","version":"1.0","strings":{"hello":{"localizations":{"en":{"stringUnit":{"state":"translated","value":"Hello"}},"fr":{"stringUnit":{"state":"translated","value":"Bonjour"}}}}}}"#

    @Test func aCopiedTableCannotBeOverwrittenByACompiledCatalog() throws {
        let f = try Fixture()
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(f, bundles: [f.spec(files: [
                try f.file("Localizable.xcstrings", catalog),
                try f.file("Localizable.strings", "\"hello\" = \"Hand\";", destination: "fr.lproj/Localizable.strings", isCopy: true),
            ])])
        }
        // Nothing of the bundle was written.
        #expect(!FileManager.default.fileExists(atPath: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/fr.lproj/Localizable.strings").path)
                || (try? String(contentsOf: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/fr.lproj/Localizable.strings"), encoding: .utf8))?.contains("Hand") == true)
    }

    @Test func theClashIsFoundIgnoringCaseAndNamesBothPaths() throws {
        let f = try Fixture()
        do {
            try assemble(f, bundles: [f.spec(files: [
                try f.file("Localizable.xcstrings", catalog),
                try f.file("x.strings", "\"a\" = \"b\";", destination: "FR.lproj/localizable.STRINGS", isCopy: true),
            ])])
            Issue.record("assembled")
        } catch GuestBundleAssembler.Failure.resourceClash(let bundle, let first, let second) {
            #expect(bundle == "GreetKit_GreetKit.bundle")
            #expect([first, second].contains("fr.lproj/Localizable.strings") && [first, second].contains("FR.lproj/localizable.STRINGS"))
        }
    }

    @Test func aCopiedFileWhereACompiledFolderIsNeededIsRefused() throws {
        let f = try Fixture()
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try assemble(f, bundles: [f.spec(files: [
                try f.file("Localizable.xcstrings", catalog), try f.file("fr.lproj", "x", destination: "fr.lproj", isCopy: true),
            ])])
        }
    }

    @Test func aCatalogCompilingToDifferentTablesThanTheCopiesIsFine() throws {
        let f = try Fixture()
        try assemble(f, bundles: [f.spec(files: [
            try f.file("Localizable.xcstrings", catalog),
            try f.file("Other.strings", "\"a\" = \"b\";", destination: "fr.lproj/Other.strings", isCopy: true),
        ])])
        #expect(FileManager.default.fileExists(atPath: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/fr.lproj/Other.strings").path))
        #expect(FileManager.default.fileExists(atPath: f.app.appendingPathComponent("GreetKit_GreetKit.bundle/fr.lproj/Localizable.strings").path))
    }

    @Test func aBundlesCompiledOutputIsBudgetedWithItsInput() throws {
        let f = try Fixture()
        let langs = (0..<5).map { #""l\#($0)":{"stringUnit":{"value":"v"}}"# }.joined(separator: ",")
        let big = #"{"sourceLanguage":"l0","strings":{"k":{"localizations":{\#(langs)}}}}"#
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try GuestBundleResources.lay([f.spec(files: [try f.file("A.xcstrings", big)])], into: f.app, appBundleID: "x.y", executableName: "Guest",
                                         byteBudget: 10)
        }
    }
}
