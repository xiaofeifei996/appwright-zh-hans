import Foundation

/// Why a string catalog can't be compiled. Both cases name the file, so the build shows them like a compile error.
public enum CatalogError: Error, Equatable, LocalizedError {
    case malformed(file: String, reason: String)
    case unsupported(key: String, file: String)
    /// The catalog, or what it compiles to, is bigger than the budget allows. `reason` completes "<file> …".
    case overBudget(file: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let file, let reason): "\(file) isn't a valid string catalog: \(reason)"
        case .unsupported(let key, let file):
            "\(file): \"\(key)\" uses a device variation, which isn't supported. Use a plain string or a plural variation instead."
        case .overBudget(let file, let reason): "\(file) \(reason)"
        }
    }

    /// The file the error is about, as the catalog's path in `Assets/`.
    public var file: String {
        switch self {
        case .malformed(let file, _), .unsupported(_, let file), .overBudget(let file, _): file
        }
    }
}

/// What one catalog may cost, checked while compiling so a small file can't expand into an unbounded set of tables.
public struct CatalogLimits: Equatable, Sendable {
    /// The catalog file itself, in bytes. Checked before it is parsed.
    public var maxInputBytes: Int
    /// Distinct languages, source included. Each becomes a `<lang>.lproj` folder with up to two tables.
    public var maxLanguages: Int
    /// Keys in `strings`.
    public var maxEntries: Int
    /// The compiled tables of all languages together, in bytes.
    public var maxOutputBytes: Int

    public init(maxInputBytes: Int = 4 << 20, maxLanguages: Int = 40, maxEntries: Int = 5_000, maxOutputBytes: Int = 8 << 20) {
        self.maxInputBytes = maxInputBytes; self.maxLanguages = maxLanguages; self.maxEntries = maxEntries; self.maxOutputBytes = maxOutputBytes
    }

    public static let standard = CatalogLimits()
}

/// A `.xcstrings` catalog as the `.strings` and `.stringsdict` tables of each language.
public struct CompiledCatalog: Equatable, Sendable {
    public struct Tables: Equatable, Sendable {
        /// A plist dictionary of the plain strings (possibly empty).
        public let strings: Data
        /// Present only when some key has plural variations or substitutions.
        public let stringsdict: Data?
    }

    public let sourceLanguage: String
    public let perLanguage: [String: Tables]
}

/// Compiles Xcode's String Catalog format to the tables Foundation reads at run time. Pure Foundation, so it runs inside
/// the assembler on device. It supports `stringUnit` values and `plural` variations (also inside `substitutions`); a
/// `device` variation is rejected. A key with no usable value in a language is left out of that language's tables, so
/// the lookup falls back to the development language as on a normal build.
///
/// The output is checked against `xcstringstool` by scripts/check-xcstrings-oracle.sh. It differs from Xcode on purpose
/// in four places: a `new` source string with a value is kept (Xcode drops it unless the key is `manual`); a `new`
/// translation with no value is left out (Xcode writes an empty string, which shows blank instead of falling back); a
/// missing translation never becomes `key = key` (Xcode does that for a manual plural, which would hide the development
/// language's plural); and `device` variations and a plural with no `other` case are rejected.
public enum StringsCatalogCompiler {
    private static let pluralCategories: Set<String> = ["zero", "one", "two", "few", "many", "other"]

    public static func compile(_ data: Data, path: String, limits: CatalogLimits = .standard) throws(CatalogError) -> CompiledCatalog {
        func fail(_ reason: String) -> CatalogError { .malformed(file: path, reason: reason) }
        func over(_ reason: String) -> CatalogError { .overBudget(file: path, reason: reason) }
        guard data.count <= limits.maxInputBytes else {
            throw over("is \(data.count) bytes, over the \(limits.maxInputBytes) byte limit for a catalog")
        }
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) } catch {
            throw fail((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription)
        }
        guard let catalog = root as? [String: Any] else { throw fail("the top level must be an object") }
        guard let source = catalog["sourceLanguage"] as? String, !source.isEmpty else { throw fail("\"sourceLanguage\" is missing") }
        guard isLanguageCode(source) else { throw fail("\"\(source)\" isn't a language code") }
        guard let entries = catalog["strings"] as? [String: Any] else { throw fail("\"strings\" is missing or isn't an object") }

        guard entries.count <= limits.maxEntries else {
            throw over("has \(entries.count) entries; a catalog can have at most \(limits.maxEntries)")
        }
        var plain: [String: [String: String]] = [source: [:]]
        var seen: Set<String> = [source]
        var plurals: [String: [String: [String: Any]]] = [:]
        for key in entries.keys.sorted() {
            guard let entry = entries[key] as? [String: Any] else { throw fail("\"\(key)\" isn't an object") }
            guard let localizations = entry["localizations"] as? [String: Any] else { continue }
            for language in localizations.keys.sorted() {
                guard isLanguageCode(language) else { throw fail("\"\(language)\" isn't a language code") }
                seen.insert(language)
                guard seen.count <= limits.maxLanguages else { throw over("has more than \(limits.maxLanguages) languages") }
                guard let localization = localizations[language] as? [String: Any] else { throw fail("\"\(key)\" in \(language) isn't an object") }
                switch try Localization.read(localization, key: key, language: language, file: path) {
                case .text(let value): plain[language, default: [:]][key] = value
                case .table(let table): plurals[language, default: [:]][key] = table
                case nil: break
                }
            }
        }
        let languages = Set(plain.keys).union(plurals.keys)
        var tables: [String: CompiledCatalog.Tables] = [:]
        var outputBytes = 0
        for language in languages.sorted() {
            var dictionary: Data?
            if let entries = plurals[language] { dictionary = try serialize(entries, path: path) }
            let strings = try serialize(plain[language] ?? [:], path: path)
            outputBytes += strings.count + (dictionary?.count ?? 0)
            guard outputBytes <= limits.maxOutputBytes else { throw over("has compiled tables over \(limits.maxOutputBytes) bytes") }
            tables[language] = CompiledCatalog.Tables(strings: strings, stringsdict: dictionary)
        }
        return CompiledCatalog(sourceLanguage: source, perLanguage: tables)
    }

    /// Language codes become `<code>.lproj` folder names, so only `en`, `pt-BR`, `zh-Hans`, `es_419` shapes pass.
    private static func isLanguageCode(_ code: String) -> Bool {
        code.count <= 32 && code.range(of: #"^[A-Za-z0-9]+([-_][A-Za-z0-9]+)*$"#, options: .regularExpression) != nil
    }

    private static func serialize(_ dictionary: [String: Any], path: String) throws(CatalogError) -> Data {
        do { return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0) } catch {
            throw .malformed(file: path, reason: error.localizedDescription)
        }
    }

    /// One key in one language: a string for `.strings`, or the entry for `.stringsdict`.
    private enum Localization {
        case text(String)
        case table([String: Any])

        static func read(_ localization: [String: Any], key: String, language: String, file: String) throws(CatalogError) -> Localization? {
            func fail(_ reason: String) -> CatalogError { .malformed(file: file, reason: "\"\(key)\" in \(language): \(reason)") }
            if let substitutions = localization["substitutions"] as? [String: Any], !substitutions.isEmpty {
                guard let format = try stringValue(localization["stringUnit"], key: key, file: file) else {
                    throw fail("a string with substitutions needs a \"stringUnit\" value naming them")
                }
                return .table(try substitutionTable(format: format, substitutions: substitutions, key: key, language: language, file: file))
            }
            if let variations = localization["variations"] as? [String: Any] {
                if variations["device"] != nil { throw .unsupported(key: key, file: file) }
                guard let plural = variations["plural"] as? [String: Any] else {
                    throw fail("only plural variations are supported (found \(variations.keys.sorted().joined(separator: ", ")))")
                }
                return .table(try topLevelPlural(plural, key: key, language: language, file: file))
            }
            return try stringValue(localization["stringUnit"], key: key, file: file).map(Localization.text)
        }

        /// The value of a `stringUnit`, nil when it has none (a `state: "new"` placeholder).
        private static func stringValue(_ unit: Any?, key: String, file: String) throws(CatalogError) -> String? {
            guard let unit else { return nil }
            guard let dictionary = unit as? [String: Any] else { throw .malformed(file: file, reason: "\"\(key)\": \"stringUnit\" isn't an object") }
            guard let value = dictionary["value"] as? String, !(value.isEmpty && dictionary["state"] as? String == "new") else { return nil }
            return value
        }

        /// The strings of a plural's categories, in category order. A form with no value is left out.
        private static func pluralForms(_ cases: [String: Any], key: String, language: String, file: String) throws(CatalogError) -> [String: String] {
            func fail(_ reason: String) -> CatalogError { .malformed(file: file, reason: "\"\(key)\" in \(language): \(reason)") }
            var forms: [String: String] = [:]
            for category in cases.keys.sorted() {
                guard pluralCategories.contains(category) else { throw fail("\"\(category)\" isn't a plural category") }
                guard let form = cases[category] as? [String: Any] else { throw fail("the \(category) case isn't an object") }
                if (form["variations"] as? [String: Any])?["device"] != nil { throw .unsupported(key: key, file: file) }
                guard let value = try stringValue(form["stringUnit"], key: key, file: file) else { continue }
                forms[category] = value
            }
            guard forms["other"] != nil else { throw fail("a plural needs an \"other\" case with a value") }
            return forms
        }

        private static func pluralVariable(valueType: String, forms: [String: String]) -> [String: Any] {
            var variable: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": valueType]
            for (category, value) in forms { variable[category] = value }
            return variable
        }

        /// A plural over the whole string: `%#@value@`. The number is the first numeric specifier, as Xcode finds it. When
        /// it isn't the first argument, every specifier is numbered (`%1$@ … %2$lld`) and the variable points at its
        /// position (`%2$#@value@`), so `%@ has %lld messages` doesn't hand the string to the plural rule.
        private static func topLevelPlural(_ cases: [String: Any], key: String, language: String, file: String) throws(CatalogError) -> [String: Any] {
            let forms = try pluralForms(cases, key: key, language: language, file: file)
            let reference = (forms["other"].map { [$0] } ?? []) + forms.sorted { $0.key < $1.key }.map(\.value)
            guard let number = reference.lazy.compactMap({ Specifier.numeric(in: $0) }).first else {
                throw .malformed(file: file, reason: "\"\(key)\" in \(language): a plural has to use the number (for example %lld) in at least one case")
            }
            let numbered = number.position == 1 ? forms : forms.mapValues(Specifier.numbering)
            return ["NSStringLocalizedFormatKey": number.position == 1 ? "%#@value@" : "%\(number.position)$#@value@",
                    "value": pluralVariable(valueType: number.valueType, forms: numbered)]
        }

        /// What a substitution's `formatSpecifier` may be: printf flags, width, precision, a length modifier and a
        /// conversion, at most 16 characters. It is copied into every `%arg`, so it is checked before any expansion.
        private static let specifierPattern = try! NSRegularExpression(
            pattern: #"^[-+ #0]*[0-9]*(\.[0-9]+)?(hh|h|ll|l|q|z|t|j|L)?[@dDuUxXoOfeEgGcCsSpaAiF]$"#)
        private static let maxSpecifierLength = 16
        /// `%arg` placeholders in one plural form.
        private static let maxArgPlaceholders = 32

        private static func isFormatSpecifier(_ text: String) -> Bool {
            guard text.utf8.count <= maxSpecifierLength else { return false }
            return specifierPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }

        /// A format with several plural variables, each its own substitution. `argNum` pins the variable to an
        /// argument position, which is how a translation reorders them.
        private static func substitutionTable(format: String, substitutions: [String: Any], key: String, language: String,
                                              file: String) throws(CatalogError) -> [String: Any] {
            func fail(_ reason: String) -> CatalogError { .malformed(file: file, reason: "\"\(key)\" in \(language): \(reason)") }
            var table: [String: Any] = [:]
            var positionalFormat = format
            for name in substitutions.keys.sorted() {
                guard let substitution = substitutions[name] as? [String: Any] else { throw fail("substitution \"\(name)\" isn't an object") }
                guard let variations = substitution["variations"] as? [String: Any] else { throw fail("substitution \"\(name)\" has no variations") }
                if variations["device"] != nil { throw .unsupported(key: key, file: file) }
                guard let plural = variations["plural"] as? [String: Any] else { throw fail("substitution \"\(name)\" needs a plural variation") }
                let specifier = (substitution["formatSpecifier"] as? String) ?? "lld"
                guard isFormatSpecifier(specifier) else {
                    throw fail("substitution \"\(name)\" has a formatSpecifier that isn't a printf conversion (like lld, d, @ or .2f)")
                }
                let position = substitution["argNum"] as? Int
                let argument = "%" + (position.map { "\($0)$" } ?? "") + specifier
                let forms = try pluralForms(plural, key: key, language: language, file: file)
                for (category, form) in forms where form.components(separatedBy: "%arg").count - 1 > maxArgPlaceholders {
                    throw fail("the \(category) case of \"\(name)\" has more than \(maxArgPlaceholders) %arg placeholders")
                }
                table[name] = pluralVariable(valueType: specifier, forms: forms.mapValues { $0.replacingOccurrences(of: "%arg", with: argument) })
                if let position {
                    positionalFormat = positionalFormat.replacingOccurrences(of: "%#@\(name)@", with: "%\(position)$#@\(name)@")
                }
            }
            table["NSStringLocalizedFormatKey"] = positionalFormat
            return table
        }
    }
}

/// The printf-style specifiers of a format string: enough to find the number a plural is about and to number the rest.
private enum Specifier {
    /// `%`, an optional `N$` position, flags, width, precision, a length modifier and the conversion.
    private static let pattern = try! NSRegularExpression(
        pattern: #"%(?:(\d+)\$)?[-+ #0]*(?:\d+|\*)?(?:\.\d+)?(hh|h|ll|l|q|z|t|j|L)?([a-zA-Z@])"#)
    private static let numericConversions = Set("dDiuUoOxXfFeEgGaA")

    struct Match {
        let range: NSRange
        let position: Int?
        let valueType: String
        let isNumeric: Bool
    }

    /// Every specifier but `%%`, in order.
    static func matches(in text: String) -> [Match] {
        let ns = text as NSString
        var literal = ns.range(of: "%%")
        var skipped: [NSRange] = []
        while literal.location != NSNotFound {
            skipped.append(literal)
            let next = literal.location + 2
            literal = ns.range(of: "%%", range: NSRange(location: next, length: ns.length - next))
        }
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            if skipped.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { return nil }
            let length = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
            let conversion = ns.substring(with: match.range(at: 3))
            let position = match.range(at: 1).location == NSNotFound ? nil : Int(ns.substring(with: match.range(at: 1)))
            return Match(range: match.range, position: position, valueType: length + conversion,
                         isNumeric: conversion.count == 1 && numericConversions.contains(conversion.first!))
        }
    }

    /// The first numeric specifier, with the argument position it reads (explicit, or its place among the unnumbered).
    static func numeric(in text: String) -> (position: Int, valueType: String)? {
        var next = 1
        for match in matches(in: text) {
            let position = match.position ?? next
            if match.position == nil { next += 1 }
            if match.isNumeric { return (position, match.valueType) }
        }
        return nil
    }

    /// The text with every unnumbered specifier given its position (`%@` -> `%1$@`); numbered ones stay.
    static func numbering(_ text: String) -> String {
        let ns = text as NSString
        var result = ""
        var cursor = 0
        var next = 1
        for match in matches(in: text) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let specifier = ns.substring(with: match.range)
            if match.position == nil {
                result += "%\(next)$" + specifier.dropFirst()
                next += 1
            } else {
                result += specifier
            }
            cursor = match.range.location + match.range.length
        }
        return result + ns.substring(from: cursor)
    }
}
