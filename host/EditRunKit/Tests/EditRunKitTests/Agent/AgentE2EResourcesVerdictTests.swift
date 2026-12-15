import Foundation
import Testing
@testable import EditRunKit

private let deck = Data(#"["a","b","c","d","e"]"#.utf8)

private func evidence(deck found: Data?? = nil, french: String?? = nil, stringsdict: Bool = true, catalog: Bool = false,
                      localizations: [String]?? = nil, region: String?? = nil, bundleID: String?? = nil, greeting: String?? = nil,
                      bundleFrench: Bool = true, compiled: [String]? = nil, pinned: Bool = true) -> AgentE2EResourcesEvidence {
    AgentE2EResourcesEvidence(
        deck: found ?? deck, expectedDeck: deck, frenchStrings: french ?? "\"greeting\" = \"Bonjour\";\n", hasFrenchStringsdict: stringsdict,
        hasCatalogInApp: catalog, localizations: localizations ?? ["en", "fr"], developmentRegion: region ?? "en",
        greetBundleIdentifier: bundleID ?? "studio.blackpaw.guest.app.GreetKit.GreetKit", greetingFile: greeting ?? "Hello from GreetKit\n",
        greetBundleHasFrench: bundleFrench, compiledNames: compiled ?? ["TallyKit", "WordKit", "GreetKit"], greetKitPinned: pinned)
}

private func build(_ ok: Bool = true, skipped: Bool? = false, packages: [String]? = []) -> AgentE2EBuild {
    AgentE2EBuild(succeeded: ok, errorCount: ok ? 0 : 1, firstErrorFile: nil, firstErrorLine: nil, hasGuest: ok, compileSkipped: skipped, compiledPackages: packages)
}

private func failed() -> AgentE2EBuild {
    AgentE2EBuild(succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift", firstErrorLine: 7, hasGuest: false)
}

/// The eight builds: the package script's six, then a resources app edit (no package compile) and the GreetKit build.
private func builds(seventh: AgentE2EBuild = build(), eighth: AgentE2EBuild = build(packages: ["GreetKit"])) -> [AgentE2EBuild] {
    [failed(), build(packages: nil), build(packages: nil), build(skipped: true, packages: nil), build(packages: ["TallyKit", "WordKit"]),
     build(packages: []), seventh, eighth]
}

private func verdict(_ builds: [AgentE2EBuild]? = nil, _ resources: AgentE2EResourcesEvidence = evidence(),
                     written: [String] = ["data.json", "data.json", "Decks/deck.json", "Localizable.xcstrings"]) -> (pass: Bool, reasons: [String]) {
    AgentE2EVerdict.evaluate(
        builds: builds ?? AgentE2EResourcesVerdictTestsHelpers.eight, outcome: "succeeded", failedBuilds: 1, launchCount: 1, postRequestLaunches: 0,
        expectedErrorFile: "ContentView.swift", expectedErrorLine: 7, designGuideReads: 1, docsLookups: 1,
        events: ["read design guide overview", "looked up docs documentation/swiftui/list"],
        assets: AgentE2EAssetEvidence(packagedFiles: [:], expectedFiles: [:], downloads: [], expectedDownloads: [],
                                      assetsWritten: written.map { AssetWriteRecord(name: $0, bytes: 1) }),
        packages: AgentE2EPackageEvidence(
            records: [PackageRecord(url: AgentE2EPackageEvidence.root, tag: "1.0.0", products: ["WordKit"]),
                      PackageRecord(url: AgentE2EPackageEvidence.dependency, tag: "1.1.0", products: ["TallyKit"])],
            compiledNames: ["TallyKit", "WordKit"], executableHasPackageCode: true),
        resources: resources)
}

private enum AgentE2EResourcesVerdictTestsHelpers { static let eight = builds() }

@Suite struct AgentE2EResourcesVerdictTests {
    @Test func theExpectedRunHasNoReasons() {
        #expect(evidence().reasons.isEmpty)
        let v = verdict()
        #expect(v.pass, "\(v.reasons)")
    }

    @Test func theRunNeedsEightBuildsWhenResourcesAreChecked() {
        let v = verdict(Array(builds().dropLast()))
        #expect(v.reasons.contains { $0.contains("7 builds") && $0.contains("expected 8") })
    }

    @Test func failsWhenTheFolderAssetIsMissingOrWrong() {
        #expect(evidence(deck: .some(nil)).reasons.contains { $0.contains("Decks/deck.json") })
        #expect(evidence(deck: Data("[]".utf8)).reasons.contains { $0.contains("Decks/deck.json") })
    }

    @Test func failsWhenTheCatalogWasNotCompiled() {
        #expect(evidence(french: .some(nil)).reasons.contains { $0.contains("fr.lproj/Localizable.strings") })
        #expect(evidence(stringsdict: false).reasons.contains { $0.contains("stringsdict") })
        #expect(evidence(catalog: true).reasons.contains { $0.contains("xcstrings") })
    }

    @Test func failsWhenTheFrenchTableLacksTheGreeting() {
        #expect(evidence(french: "\"other\" = \"x\";").reasons.contains { $0.contains("Bonjour") })
    }

    @Test func failsOnTheWrongLocalizationsOrRegion() {
        #expect(evidence(localizations: ["en"]).reasons.contains { $0.contains("CFBundleLocalizations") })
        #expect(evidence(localizations: .some(nil)).reasons.contains { $0.contains("CFBundleLocalizations") })
        #expect(evidence(region: "fr").reasons.contains { $0.contains("CFBundleDevelopmentRegion") })
    }

    @Test func failsWhenThePackageBundleIsMissingOrMisnamed() {
        #expect(evidence(bundleID: .some(nil)).reasons.contains { $0.contains("GreetKit_GreetKit.bundle") })
        #expect(evidence(bundleID: "x.y").reasons.contains { $0.contains("CFBundleIdentifier") })
        #expect(evidence(greeting: .some(nil)).reasons.contains { $0.contains("greeting.txt") })
        #expect(evidence(bundleFrench: false).reasons.contains { $0.contains("fr.lproj") })
    }

    @Test func failsWhenGreetKitWasNotPinnedOrCompiled() {
        #expect(evidence(pinned: false).reasons.contains { $0.contains("GreetKit") && $0.contains("pin") })
        #expect(evidence(compiled: ["TallyKit", "WordKit"]).reasons.contains { $0.contains("compiledPackage") && $0.contains("GreetKit") })
    }

    @Test func buildSevenIsAnAppEditAndBuildEightCompilesGreetKit() {
        let seventh = verdict(builds(seventh: build(packages: ["WordKit"]), eighth: build(packages: ["GreetKit"])))
        #expect(seventh.reasons.contains { $0.contains("build 7") })
        let eighth = verdict(builds(eighth: build(packages: [])))
        #expect(eighth.reasons.contains { $0.contains("build 8") && $0.contains("GreetKit") })
        #expect(verdict(builds(seventh: build(false))).reasons.contains { $0.contains("build 7") })
    }

    @Test func theTwoNewAssetWritesAreExpected() {
        #expect(verdict(written: ["data.json", "data.json"]).reasons.contains { $0.contains("assetsWritten") })
        #expect(verdict(written: ["data.json", "data.json", "Decks/deck.json", "Localizable.xcstrings", "extra.json"]).reasons.contains { $0.contains("assetsWritten") })
    }

    @Test func inspectReadsAPackagedApp() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("E2EInspect-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        func put(_ path: String, _ text: String) throws {
            let url = app.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try put("Decks/deck.json", String(decoding: deck, as: UTF8.self))
        try put("fr.lproj/Localizable.strings", "\"greeting\" = \"Bonjour\";")
        try put("fr.lproj/Localizable.stringsdict", "<plist/>")
        try put("GreetKit_GreetKit.bundle/greeting.txt", "Hello from GreetKit\n")
        try put("GreetKit_GreetKit.bundle/fr.lproj/Localizable.strings", "\"hello\" = \"Bonjour\";")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleLocalizations": ["en", "fr"], "CFBundleDevelopmentRegion": "en"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "g.GreetKit.GreetKit"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("GreetKit_GreetKit.bundle/Info.plist"))
        let read = AgentE2EResourcesEvidence.inspect(app: app, expectedDeck: deck, compiledNames: ["GreetKit"], greetKitPinned: true)
        #expect(read.deck == deck)
        #expect(read.frenchStrings?.contains("Bonjour") == true)
        #expect(read.hasFrenchStringsdict && !read.hasCatalogInApp)
        #expect(read.localizations == ["en", "fr"] && read.developmentRegion == "en")
        #expect(read.greetBundleIdentifier == "g.GreetKit.GreetKit")
        #expect(read.greetingFile == "Hello from GreetKit\n")
        #expect(read.greetBundleHasFrench)
        let missing = AgentE2EResourcesEvidence.inspect(app: app.appendingPathComponent("nope"), expectedDeck: deck, compiledNames: [], greetKitPinned: false)
        #expect(missing.deck == nil && missing.localizations == nil && missing.greetBundleIdentifier == nil)
    }
}
