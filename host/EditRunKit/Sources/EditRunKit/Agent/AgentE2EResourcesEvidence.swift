import Foundation

/// What the resources part of `-agent-e2e` left in the last packaged `.app`: a folder asset, a compiled string catalog,
/// and a package's resource bundle. The simulator's guest runs no code, so this checks the bundle's layout; the run-time
/// behaviour (the deck loads, the greeting is French, `Bundle.module` resolves) is checked on a device.
public struct AgentE2EResourcesEvidence: Codable, Equatable, Sendable {
    /// Builds this part adds to the package script's six: an app edit using the folder asset and catalog, then GreetKit.
    public static let extraBuilds = 2
    public static let writtenNames = ["Decks/deck.json", "Localizable.xcstrings"]
    public static let packageBundle = "GreetKit_GreetKit.bundle"
    public static let packageName = "GreetKit"
    public static let languages = ["en", "fr"]
    public static let region = "en"
    public static let greeting = "Bonjour"

    public let deck: Data?
    public let expectedDeck: Data
    public let frenchStrings: String?
    public let hasFrenchStringsdict: Bool
    public let hasCatalogInApp: Bool
    public let localizations: [String]?
    public let developmentRegion: String?
    public let greetBundleIdentifier: String?
    public let greetingFile: String?
    public let greetBundleHasFrench: Bool
    public let compiledNames: [String]
    public let greetKitPinned: Bool

    public init(deck: Data?, expectedDeck: Data, frenchStrings: String?, hasFrenchStringsdict: Bool, hasCatalogInApp: Bool,
                localizations: [String]?, developmentRegion: String?, greetBundleIdentifier: String?, greetingFile: String?,
                greetBundleHasFrench: Bool, compiledNames: [String], greetKitPinned: Bool) {
        self.deck = deck; self.expectedDeck = expectedDeck; self.frenchStrings = frenchStrings
        self.hasFrenchStringsdict = hasFrenchStringsdict; self.hasCatalogInApp = hasCatalogInApp
        self.localizations = localizations; self.developmentRegion = developmentRegion
        self.greetBundleIdentifier = greetBundleIdentifier; self.greetingFile = greetingFile
        self.greetBundleHasFrench = greetBundleHasFrench; self.compiledNames = compiledNames; self.greetKitPinned = greetKitPinned
    }

    /// Reads the evidence off a packaged `.app` (everything is nil or false when it isn't there).
    public static func inspect(app: URL, expectedDeck: Data, compiledNames: [String], greetKitPinned: Bool) -> AgentE2EResourcesEvidence {
        func data(_ path: String) -> Data? { try? Data(contentsOf: app.appendingPathComponent(path)) }
        func text(_ path: String) -> String? { data(path).map { String(decoding: $0, as: UTF8.self) } }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: app.appendingPathComponent(path).path) }
        func plist(_ path: String) -> [String: Any]? {
            data(path).flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
        }
        let info = plist("Info.plist")
        let bundle = packageBundle
        return AgentE2EResourcesEvidence(
            deck: data("Decks/deck.json"), expectedDeck: expectedDeck, frenchStrings: text("fr.lproj/Localizable.strings"),
            hasFrenchStringsdict: exists("fr.lproj/Localizable.stringsdict"), hasCatalogInApp: exists("Localizable.xcstrings"),
            localizations: info?["CFBundleLocalizations"] as? [String], developmentRegion: info?["CFBundleDevelopmentRegion"] as? String,
            greetBundleIdentifier: plist("\(bundle)/Info.plist")?["CFBundleIdentifier"] as? String,
            greetingFile: text("\(bundle)/greeting.txt"), greetBundleHasFrench: exists("\(bundle)/fr.lproj/Localizable.strings"),
            compiledNames: compiledNames, greetKitPinned: greetKitPinned)
    }

    var reasons: [String] {
        var reasons: [String] = []
        if deck != expectedDeck { reasons.append("Decks/deck.json in the packaged .app is \(deck.map { "\($0.count) bytes that differ" } ?? "missing")") }
        if let frenchStrings {
            if !frenchStrings.contains(Self.greeting) { reasons.append("fr.lproj/Localizable.strings has no \(Self.greeting)") }
        } else {
            reasons.append("fr.lproj/Localizable.strings is missing from the packaged .app")
        }
        if !hasFrenchStringsdict { reasons.append("fr.lproj/Localizable.stringsdict (the plural) is missing from the packaged .app") }
        if hasCatalogInApp { reasons.append("Localizable.xcstrings is in the packaged .app; it should be compiled, not copied") }
        if localizations != Self.languages { reasons.append("CFBundleLocalizations is \(localizations.map(String.init(describing:)) ?? "missing"), expected \(Self.languages)") }
        if developmentRegion != Self.region { reasons.append("CFBundleDevelopmentRegion is \(developmentRegion ?? "missing"), expected \(Self.region)") }
        if let greetBundleIdentifier {
            if !greetBundleIdentifier.hasSuffix(".GreetKit.GreetKit") { reasons.append("\(Self.packageBundle) has CFBundleIdentifier \(greetBundleIdentifier), expected one ending .GreetKit.GreetKit") }
        } else {
            reasons.append("\(Self.packageBundle)/Info.plist is missing from the packaged .app")
        }
        if greetingFile == nil { reasons.append("\(Self.packageBundle)/greeting.txt is missing from the packaged .app") }
        if !greetBundleHasFrench { reasons.append("\(Self.packageBundle)/fr.lproj/Localizable.strings is missing from the packaged .app") }
        if !greetKitPinned { reasons.append("agent.json packages has no \(Self.packageName) pin") }
        if !compiledNames.contains(Self.packageName) { reasons.append("the log has no compiledPackage row for \(Self.packageName)") }
        return reasons
    }
}
