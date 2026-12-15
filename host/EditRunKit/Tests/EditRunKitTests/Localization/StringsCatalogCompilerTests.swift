import Testing
import Foundation
@testable import EditRunKit

private func catalogFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "xcstrings", subdirectory: "Fixtures/Catalogs"))
    return try Data(contentsOf: url)
}

private func compiled(_ name: String) throws -> CompiledCatalog {
    try StringsCatalogCompiler.compile(catalogFixture(name), path: "\(name).xcstrings")
}

private func dictionary(_ data: Data?) throws -> [String: Any] {
    let data = try #require(data)
    return try #require(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
}

private func strings(_ catalog: CompiledCatalog, _ language: String) throws -> [String: String] {
    let table = try dictionary(catalog.perLanguage[language]?.strings)
    return try #require(table as? [String: String])
}

@Suite struct StringsCatalogCompilerTests {
    @Test func simpleStringUnits() throws {
        let catalog = try compiled("simple")
        #expect(catalog.sourceLanguage == "en")
        #expect(catalog.perLanguage.keys.sorted() == ["en", "fr"])
        #expect(try strings(catalog, "en") == ["greeting": "Hello", "quote \"it\"": "Say \"hi\"\nthen leave"])
        #expect(try strings(catalog, "fr") == ["greeting": "Bonjour"])
        #expect(catalog.perLanguage["en"]?.stringsdict == nil)
    }

    @Test func pluralsEmitStringsdict() throws {
        let catalog = try compiled("plurals")
        #expect(try strings(catalog, "en") == ["title": "Items"], "a plural key lives in the stringsdict only")
        let table = try dictionary(catalog.perLanguage["fr"]?.stringsdict)
        let entry = try #require(table["items.count"] as? [String: Any])
        #expect(entry["NSStringLocalizedFormatKey"] as? String == "%#@value@")
        let arg = try #require(entry["value"] as? [String: String])
        #expect(arg == ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
                        "one": "%lld élément", "other": "%lld éléments"])
    }

    @Test func substitutionPlurals() throws {
        let catalog = try compiled("substitutions")
        #expect(try strings(catalog, "en").isEmpty)
        let table = try dictionary(catalog.perLanguage["en"]?.stringsdict)
        let entry = try #require(table["summary"] as? [String: Any])
        #expect(entry["NSStringLocalizedFormatKey"] as? String == "%1$#@files@ in %2$#@folders@")
        let files = try #require(entry["files"] as? [String: String])
        #expect(files == ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
                          "one": "%1$lld file", "other": "%1$lld files"])
        let folders = try #require(entry["folders"] as? [String: String])
        #expect(folders["one"] == "%2$lld folder" && folders["other"] == "%2$lld folders")
    }

    @Test func missingTranslationOmitted() throws {
        let catalog = try compiled("missing")
        #expect(try strings(catalog, "fr") == ["both": "Les deux"])
        #expect(try strings(catalog, "en") == ["both": "Both", "englishOnly": "English only", "untranslated": "Todo"])
    }

    @Test func aPluralKeyWithNoTranslationFallsBackInsteadOfShowingItsKey() throws {
        // Xcode writes `key = key` into the other languages' .strings for a manual plural; that would shadow the
        // development language's plural at run time, so a missing translation is simply left out.
        let json = #"{"sourceLanguage":"en","strings":{"k":{"extractionState":"manual","localizations":{"en":{"variations":{"plural":{"one":{"stringUnit":{"value":"%lld a"}},"other":{"stringUnit":{"value":"%lld as"}}}}}}},"j":{"localizations":{"en":{"stringUnit":{"value":"J"}},"fr":{"stringUnit":{"value":"J-fr"}}}}}}"#
        let catalog = try StringsCatalogCompiler.compile(Data(json.utf8), path: "x.xcstrings")
        #expect(try strings(catalog, "fr") == ["j": "J-fr"])
    }

    @Test func newStateWithoutValueSkipped() throws {
        let catalog = try compiled("divergences")
        #expect(catalog.perLanguage["fr"] == nil, "an empty new translation would show a blank, not the fallback")
        #expect(try strings(catalog, "en")["fr.new.empty"] == "Todo")
        let noValue = #"{"sourceLanguage":"en","strings":{"k":{"localizations":{"en":{"stringUnit":{"value":"K"}},"de":{"stringUnit":{"state":"new"}}}}}}"#
        let lenient = try StringsCatalogCompiler.compile(Data(noValue.utf8), path: "x.xcstrings")
        #expect(lenient.perLanguage["de"] == nil, "a language with nothing to say gets no tables")
    }

    @Test func aNewSourceStringWithAValueIsKept() throws {
        #expect(try strings(compiled("divergences"), "en")["extracted.new"] == "Fresh text")
    }

    @Test func aPluralThatNeverUsesTheNumberIsRejectedLikeXcode() {
        let json = #"{"sourceLanguage":"en","strings":{"k":{"localizations":{"en":{"variations":{"plural":{"one":{"stringUnit":{"value":"%@ item"}},"other":{"stringUnit":{"value":"%@ items"}}}}}}}}}"#
        let error = #expect(throws: CatalogError.self) { try StringsCatalogCompiler.compile(Data(json.utf8), path: "x.xcstrings") }
        guard case .malformed(_, let reason)? = error else { Issue.record("expected malformed"); return }
        #expect(reason.contains("number"))
    }

    @Test func aPluralWithNoOtherCaseIsRejected() {
        let json = #"{"sourceLanguage":"en","strings":{"k":{"localizations":{"en":{"variations":{"plural":{"one":{"stringUnit":{"value":"%lld item"}}}}}}}}}"#
        #expect(throws: CatalogError.self) { try StringsCatalogCompiler.compile(Data(json.utf8), path: "x.xcstrings") }
    }

    @Test func aMixedPluralNumbersEverySpecifierAndPointsAtTheCount() throws {
        let table = try dictionary(compiled("mixed").perLanguage["en"]?.stringsdict)
        let entry = try #require(table["inbox.summary"] as? [String: Any])
        #expect(entry["NSStringLocalizedFormatKey"] as? String == "%2$#@value@")
        let value = try #require(entry["value"] as? [String: String])
        #expect(value["one"] == "%1$@ has %2$lld message" && value["other"] == "%1$@ has %2$lld messages")
    }

    @Test func aMixedPluralResolvesThroughBundleWithTheNameFirst() throws {
        let lproj = try writeLproj(for: compiled("mixed"), language: "en")
        let format = try #require(Bundle(url: lproj)).localizedString(forKey: "inbox.summary", value: "MISSING", table: nil)
        let english = Locale(identifier: "en")
        #expect(String(format: format, locale: english, arguments: ["Ana", 1 as Int]) == "Ana has 1 message")
        #expect(String(format: format, locale: english, arguments: ["Ana", 3 as Int]) == "Ana has 3 messages")
    }

    @Test func aPluralWhoseNumberIsFirstKeepsItsSpecifiersUnnumbered() throws {
        let table = try dictionary(compiled("positional").perLanguage["en"]?.stringsdict)
        let entry = try #require(table["number.first"] as? [String: Any])
        #expect(entry["NSStringLocalizedFormatKey"] as? String == "%#@value@")
        #expect((entry["value"] as? [String: String])?["other"] == "%lld of %@ items")
    }

    @Test func deviceVariationRejectedNamingKeyAndFile() throws {
        let error = #expect(throws: CatalogError.self) {
            try StringsCatalogCompiler.compile(catalogFixture("device"), path: "Menus/Localizable.xcstrings")
        }
        #expect(error == .unsupported(key: "tapHint", file: "Menus/Localizable.xcstrings"))
        let message = error?.errorDescription ?? ""
        #expect(message.contains("tapHint") && message.contains("Menus/Localizable.xcstrings") && message.contains("device"))
    }

    @Test func malformedJSONNamesFileAndReason() throws {
        let error = #expect(throws: CatalogError.self) {
            try StringsCatalogCompiler.compile(catalogFixture("malformed"), path: "Localizable.xcstrings")
        }
        guard case .malformed(let file, let reason)? = error else { Issue.record("expected malformed, got \(String(describing: error))"); return }
        #expect(file == "Localizable.xcstrings")
        #expect(!reason.isEmpty)
    }

    @Test(arguments: [
        #"[]"#, #"{"strings": {}}"#, #"{"sourceLanguage": "en"}"#, #"{"sourceLanguage": "en", "strings": []}"#,
        #"{"sourceLanguage": "en", "strings": {"k": {"localizations": {"en": {"variations": {"plural": {"several": {"stringUnit": {"value": "x"}}}}}}}}}"#,
    ])
    func wrongShapesAreMalformed(json: String) {
        let error = #expect(throws: CatalogError.self) { try StringsCatalogCompiler.compile(Data(json.utf8), path: "x.xcstrings") }
        guard case .malformed(let file, _)? = error else { Issue.record("expected malformed for \(json)"); return }
        #expect(file == "x.xcstrings")
    }

    /// The output has to work the way Foundation reads it, not just parse as a plist.
    @Test func pluralResolvesThroughBundle() throws {
        let lproj = try writeLproj(for: compiled("plurals"), language: "en")
        let bundle = try #require(Bundle(url: lproj))
        let format = bundle.localizedString(forKey: "items.count", value: "MISSING", table: nil)
        let english = Locale(identifier: "en")
        #expect(String(format: format, locale: english, arguments: [1 as Int]) == "1 item")
        #expect(String(format: format, locale: english, arguments: [2 as Int]) == "2 items")
        #expect(bundle.localizedString(forKey: "title", value: "MISSING", table: nil) == "Items")
    }

    @Test func substitutionsResolveThroughBundleInArgumentOrder() throws {
        let lproj = try writeLproj(for: compiled("substitutions"), language: "en")
        let bundle = try #require(Bundle(url: lproj))
        let format = bundle.localizedString(forKey: "summary", value: "MISSING", table: nil)
        #expect(String(format: format, locale: Locale(identifier: "en"), arguments: [1 as Int, 3 as Int]) == "1 file in 3 folders")
    }

    /// Whatever the goldens hold, our output must say the same: they are what `xcstringstool` wrote for the fixtures
    /// (see scripts/check-xcstrings-oracle.sh). Plist encoding and key order don't matter, and neither does a `key = key`
    /// pair, which Xcode writes for a manual key with no translation and which reads the same as no entry.
    @Test(arguments: ["simple", "plurals", "substitutions", "missing", "mixed", "positional"])
    func outputMatchesWhatXcstringstoolWrote(name: String) throws {
        let golden = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/CatalogOracle"))
        let ours = try compiled(name)
        var expected: [String: [String: Any]] = [:]
        for case let url as URL in try #require(FileManager.default.enumerator(at: golden, includingPropertiesForKeys: nil)) where !url.hasDirectoryPath {
            let language = url.deletingLastPathComponent().lastPathComponent.replacingOccurrences(of: ".lproj", with: "")
            expected["\(language).\(url.pathExtension)", default: [:]] = Self.comparable(try Data(contentsOf: url), isStrings: url.pathExtension == "strings")
        }
        var actual: [String: [String: Any]] = [:]
        for (language, tables) in ours.perLanguage {
            actual["\(language).strings"] = Self.comparable(tables.strings, isStrings: true)
            if let dictionary = tables.stringsdict { actual["\(language).stringsdict"] = Self.comparable(dictionary, isStrings: false) }
        }
        for table in Set(expected.keys).union(actual.keys) {
            let left = expected[table] ?? [:], right = actual[table] ?? [:]
            #expect(NSDictionary(dictionary: left).isEqual(to: right), "\(name) \(table) differs from xcstringstool")
        }
    }

    private static func comparable(_ data: Data, isStrings: Bool) -> [String: Any] {
        let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] ?? [:]
        return isStrings ? plist.filter { ($0.value as? String) != $0.key } : plist
    }

    /// The count that goes with each word must follow the translation's word order, not the argument order.
    @Test func reorderedSubstitutionsPutEachCountOnItsOwnWord() throws {
        let catalog = try compiled("positional")
        let key = "reordered.by.language"
        func rendered(_ language: String, files: Int, folders: Int) throws -> String {
            let bundle = try #require(Bundle(url: writeLproj(for: catalog, language: language)))
            let format = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
            return String(format: format, locale: Locale(identifier: language), arguments: [files, folders])
        }
        #expect(try rendered("en", files: 1, folders: 3) == "1 file in 3 folders")
        #expect(try rendered("en", files: 2, folders: 1) == "2 files in 1 folder")
        #expect(try rendered("fr", files: 1, folders: 3) == "3 dossiers dans 1 fichier")
        #expect(try rendered("fr", files: 2, folders: 1) == "1 dossier dans 2 fichiers")
        let table = try dictionary(catalog.perLanguage["fr"]?.stringsdict)
        let entry = try #require(table[key] as? [String: Any])
        #expect(entry["NSStringLocalizedFormatKey"] as? String == "%2$#@folders@ dans %1$#@files@")
    }

    @Test func aPlainPluralWithSeveralArgumentsFormatsAtRunTime() throws {
        let catalog = try compiled("mixed")
        for (language, one, other) in [("en", "Ana has 1 message", "Ana has 5 messages"), ("fr", "Ana a 1 message", "Ana a 5 messages")] {
            let bundle = try #require(Bundle(url: writeLproj(for: catalog, language: language)))
            let format = bundle.localizedString(forKey: "inbox.summary", value: "MISSING", table: nil)
            let locale = Locale(identifier: language)
            #expect(String(format: format, locale: locale, arguments: ["Ana", 1 as Int]) == one)
            #expect(String(format: format, locale: locale, arguments: ["Ana", 5 as Int]) == other)
        }
    }

    private func writeLproj(for catalog: CompiledCatalog, language: String) throws -> URL {
        let lproj = FileManager.default.temporaryDirectory.appendingPathComponent("Catalog-\(UUID().uuidString)/\(language).lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let tables = try #require(catalog.perLanguage[language])
        try tables.strings.write(to: lproj.appendingPathComponent("Localizable.strings"))
        try tables.stringsdict?.write(to: lproj.appendingPathComponent("Localizable.stringsdict"))
        return lproj
    }
}
