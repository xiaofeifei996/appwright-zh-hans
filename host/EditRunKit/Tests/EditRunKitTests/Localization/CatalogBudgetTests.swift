import Foundation
import Testing
@testable import EditRunKit

/// A catalog with `languages` languages for one key, and `entries` extra keys in the source language.
private func catalog(languages: Int = 1, entries: Int = 0, padding: Int = 0) -> Data {
    let langs = (0..<languages).map { #""l\#($0)": {"stringUnit":{"state":"translated","value":"v"}}"# }.joined(separator: ",")
    var strings = [#""k": {"localizations":{\#(langs)}}"#]
    for index in 0..<entries { strings.append(#""e\#(index)": {"localizations":{"l0":{"stringUnit":{"value":"x"}}}}"#) }
    let pad = padding > 0 ? #","comment":"\#(String(repeating: "x", count: padding))""# : ""
    return Data(#"{"sourceLanguage":"l0","strings":{\#(strings.joined(separator: ","))}\#(pad),"version":"1.0"}"#.utf8)
}

private func overBudget(_ data: Data, limits: CatalogLimits = .standard) -> CatalogError? {
    do { _ = try StringsCatalogCompiler.compile(data, path: "Menu.xcstrings", limits: limits); Issue.record("compiled"); return nil }
    catch { return error }
}

@Suite struct CatalogBudgetTests {
    @Test func atTheLanguageLimitCompilesAndOneOverFails() throws {
        let limits = CatalogLimits.standard
        _ = try StringsCatalogCompiler.compile(catalog(languages: limits.maxLanguages), path: "Menu.xcstrings", limits: limits)
        let error = overBudget(catalog(languages: limits.maxLanguages + 1))
        guard case .overBudget(let file, let reason)? = error else { Issue.record("wrong error \(String(describing: error))"); return }
        #expect(file == "Menu.xcstrings")
        #expect(reason.contains("languages") && reason.contains("\(limits.maxLanguages)"))
    }

    @Test func atTheEntryLimitCompilesAndOneOverFails() throws {
        let limits = CatalogLimits(maxEntries: 20)
        _ = try StringsCatalogCompiler.compile(catalog(entries: 19), path: "Menu.xcstrings", limits: limits)  // 19 + "k"
        let error = overBudget(catalog(entries: 20), limits: limits)
        guard case .overBudget(_, let reason)? = error else { Issue.record("wrong error \(String(describing: error))"); return }
        #expect(reason.contains("entries") && reason.contains("20"))
    }

    @Test func aCatalogFileOverTheInputLimitFailsBeforeParsing() {
        let limits = CatalogLimits(maxInputBytes: 1_000)
        let error = overBudget(catalog(padding: 2_000), limits: limits)
        guard case .overBudget(_, let reason)? = error else { Issue.record("wrong error \(String(describing: error))"); return }
        #expect(reason.contains("bytes"))
    }

    @Test func compiledOutputOverTheByteBudgetFails() throws {
        let data = catalog(languages: 5, entries: 50)
        let compiled = try StringsCatalogCompiler.compile(data, path: "Menu.xcstrings")
        let total = compiled.perLanguage.values.reduce(0) { $0 + $1.strings.count + ($1.stringsdict?.count ?? 0) }
        _ = try StringsCatalogCompiler.compile(data, path: "Menu.xcstrings", limits: CatalogLimits(maxOutputBytes: total))
        let error = overBudget(data, limits: CatalogLimits(maxOutputBytes: total - 1))
        guard case .overBudget(_, let reason)? = error else { Issue.record("wrong error \(String(describing: error))"); return }
        #expect(reason.contains("compiled"))
    }

    @Test func theErrorReadsLikeADiagnosticAndNamesTheFile() throws {
        let error = try #require(overBudget(catalog(languages: CatalogLimits.standard.maxLanguages + 1)))
        #expect(error.errorDescription?.hasPrefix("Menu.xcstrings") == true)
        #expect(error.file == "Menu.xcstrings")
    }
}

@Suite struct AssemblyBudgetTests {
    private func assets(_ catalogs: [String: Data]) throws -> [(path: String, url: URL)] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Budget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try catalogs.sorted { $0.key < $1.key }.map { name, data in
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            return (name, url)
        }
    }

    @Test func totalOutputFilesAcrossCatalogsAreCapped() throws {
        let files = try assets(["A.xcstrings": catalog(languages: 2), "B.xcstrings": catalog(languages: 2), "C.xcstrings": catalog(languages: 2)])
        _ = try GuestBundleLocalization.compile(assets: files, maxOutputFiles: 6, maxOutputBytes: 1 << 20)
        do {
            _ = try GuestBundleLocalization.compile(assets: files, maxOutputFiles: 5, maxOutputBytes: 1 << 20)
            Issue.record("compiled")
        } catch GuestBundleAssembler.Failure.catalog(.overBudget(let file, let reason)) {
            #expect(file == "C.xcstrings")
            #expect(reason.contains("files"))
        }
    }

    @Test func totalOutputBytesAcrossCatalogsAreCapped() throws {
        let files = try assets(["A.xcstrings": catalog(languages: 3, entries: 40), "B.xcstrings": catalog(languages: 3, entries: 40)])
        let one = try GuestBundleLocalization.compile(assets: [files[0]], maxOutputFiles: 100, maxOutputBytes: 1 << 20)
        let bytes = one.outputs.reduce(0) { $0 + $1.data.count }
        _ = try GuestBundleLocalization.compile(assets: files, maxOutputFiles: 100, maxOutputBytes: bytes * 2)
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try GuestBundleLocalization.compile(assets: files, maxOutputFiles: 100, maxOutputBytes: bytes * 2 - 1)
        }
    }

    @Test func aHugeCatalogFileIsRefusedWithoutReadingIt() throws {
        let files = try assets(["Big.xcstrings": catalog(padding: 5_000)])
        #expect(throws: GuestBundleAssembler.Failure.self) {
            try GuestBundleLocalization.compile(assets: files, limits: CatalogLimits(maxInputBytes: 1_000))
        }
    }

    @Test func anOverBudgetAppCatalogIsADiagnosticTheAgentCanFix() throws {
        let error = GuestBundleAssembler.Failure.catalog(.overBudget(file: "Menu.xcstrings", reason: "has more than 40 languages"))
        let diagnostics = try #require(BuildFailureMapping.diagnostics(for: error))
        #expect(diagnostics.first?.file == "Assets/Menu.xcstrings")
    }
}


@Suite struct CatalogSpecifierTests {
    /// A catalog whose one string has a substitution with `specifier` and `one`/`other` forms.
    private func catalog(specifier: String, form: String = "%arg item") -> Data {
        Data(#"""
        {"sourceLanguage":"en","version":"1.0","strings":{"k":{"localizations":{"en":{
          "stringUnit":{"state":"translated","value":"%#@n@"},
          "substitutions":{"n":{"argNum":1,"formatSpecifier":"\#(specifier)","variations":{"plural":{
            "one":{"stringUnit":{"state":"translated","value":"\#(form)"}},
            "other":{"stringUnit":{"state":"translated","value":"\#(form)s"}}}}}}}}}}}
        """#.utf8)
    }

    private func compile(_ data: Data) throws -> CompiledCatalog { try StringsCatalogCompiler.compile(data, path: "Menu.xcstrings") }

    @Test(arguments: ["lld", "d", "@", "ld", "5.2f", "-08.3lf", "hhd", "#x", "llu"])
    func ordinaryPrintfSpecifiersCompile(specifier: String) throws {
        _ = try compile(catalog(specifier: specifier))
    }

    @Test(arguments: [String(repeating: "l", count: 100_000), "lld%arg%arg", "l l", "%d", "", "lldd", "9999999999999999999d", "ld\\u0000", "lld;"])
    func invalidOrOversizedSpecifiersAreRejectedNamingKeyAndFile(specifier: String) {
        do { _ = try compile(catalog(specifier: specifier)); Issue.record("compiled \(specifier.prefix(20))") }
        catch let error as CatalogError {
            guard case .malformed(let file, let reason) = error else { Issue.record("wrong error \(error)"); return }
            #expect(file == "Menu.xcstrings")
            #expect(reason.contains("\"k\"") && reason.contains("formatSpecifier"))
            #expect(reason.count < 200, "the message doesn't echo a huge specifier")
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func aStringWithTooManyArgPlaceholdersIsRejected() throws {
        _ = try compile(catalog(specifier: "lld", form: String(repeating: "%arg ", count: 32)))
        #expect(throws: CatalogError.self) { try compile(catalog(specifier: "lld", form: String(repeating: "%arg ", count: 33))) }
    }
}
