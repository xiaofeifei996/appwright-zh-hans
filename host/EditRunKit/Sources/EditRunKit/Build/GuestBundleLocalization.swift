import Foundation

/// The localization half of assembling a guest bundle: compiles the project's string catalogs and works out the
/// `Info.plist` keys that depend on them.
enum GuestBundleLocalization {
    static let catalogExtension = "xcstrings"
    static let defaultRegion = "en"
    /// Compiled files and bytes of all catalogs together; the byte budget is a package target's resource budget.
    static let defaultMaxOutputFiles = 400
    static let defaultMaxOutputBytes = PackageLimits.standard.resourceBytes
    private static let primaryCatalog = "Localizable.xcstrings"

    /// A compiled file to write into the bundle, with the catalog it came from.
    struct Output: Equatable {
        let path: String
        let data: Data
        let catalog: String
    }

    struct Compilation {
        let outputs: [Output]
        /// Assets that go into the bundle as they are: everything but the catalogs.
        let copied: [(path: String, url: URL)]
        let developmentRegion: String
    }

    /// Compiles every `<dir>/<Table>.xcstrings` to `<dir>/<lang>.lproj/<Table>.strings` (and `.stringsdict`). Throws
    /// before anything is written, so a bad catalog can't leave a half-built bundle.
    static func compile(assets: [(path: String, url: URL)], limits: CatalogLimits = .standard,
                        maxOutputFiles: Int = defaultMaxOutputFiles, maxOutputBytes: Int = defaultMaxOutputBytes) throws -> Compilation {
        let catalogs = assets.filter { isCatalog($0.path) }
        let copied = assets.filter { !isCatalog($0.path) }
        var outputs: [Output] = []
        var regions: [String: String] = [:]  // catalog path -> source language
        var outputBytes = 0
        for catalog in catalogs.sorted(by: { $0.path < $1.path }) {
            // The size is read from the file system first, so an oversized catalog is never loaded.
            let size = (try? FileManager.default.attributesOfItem(atPath: catalog.url.path)[.size] as? Int) ?? 0
            guard size <= limits.maxInputBytes else {
                throw GuestBundleAssembler.Failure.catalog(.overBudget(
                    file: catalog.path, reason: "is \(size) bytes, over the \(limits.maxInputBytes) byte limit for a catalog"))
            }
            var perCatalog = limits
            perCatalog.maxOutputBytes = min(limits.maxOutputBytes, max(0, maxOutputBytes - outputBytes))
            let compiled: CompiledCatalog
            do { compiled = try StringsCatalogCompiler.compile(Data(contentsOf: catalog.url), path: catalog.path, limits: perCatalog) } catch let error as CatalogError {
                throw GuestBundleAssembler.Failure.catalog(error)
            }
            let files = compiled.perLanguage.values.reduce(0) { $0 + ($1.stringsdict == nil ? 1 : 2) }
            if outputs.count + files > maxOutputFiles {
                throw GuestBundleAssembler.Failure.catalog(.overBudget(file: catalog.path, reason: "would bring the compiled files to more than \(maxOutputFiles)"))
            }
            outputBytes += compiled.perLanguage.values.reduce(0) { $0 + $1.strings.count + ($1.stringsdict?.count ?? 0) }
            regions[catalog.path] = compiled.sourceLanguage
            let (directory, table) = split(catalog.path)
            for (language, tables) in compiled.perLanguage.sorted(by: { $0.key < $1.key }) {
                let base = directory + language + ".lproj/" + table
                outputs.append(Output(path: base + ".strings", data: tables.strings, catalog: catalog.path))
                if let dictionary = tables.stringsdict { outputs.append(Output(path: base + ".stringsdict", data: dictionary, catalog: catalog.path)) }
            }
        }
        let taken = Dictionary(copied.map { ($0.path.lowercased(), $0.path) }, uniquingKeysWith: { first, _ in first })
        for output in outputs {
            if let existing = taken[output.path.lowercased()] {
                throw GuestBundleAssembler.Failure.compiledOutputClash(catalog: output.catalog, output: output.path, existing: existing)
            }
        }
        return Compilation(outputs: outputs, copied: copied, developmentRegion: developmentRegion(regions: regions))
    }

    /// The source language of the root `Localizable.xcstrings`; else of the first one in path order; else `en`.
    private static func developmentRegion(regions: [String: String]) -> String {
        if let root = regions[primaryCatalog] { return root }
        let first = regions.keys.sorted().first { $0.split(separator: "/").last.map(String.init) == primaryCatalog }
        return first.flatMap { regions[$0] } ?? defaultRegion
    }

    /// The languages of the `.lproj` folders under `app`, sorted and without duplicates. Package resource bundles are
    /// not searched: their languages are the package's, not the app's. `Base` is a layout, not a language.
    static func languages(in app: URL) -> [String] {
        var found: Set<String> = []
        func walk(_ directory: URL) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names {
                var isDirectory: ObjCBool = false
                let url = directory.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                if name.hasSuffix(".bundle") { continue }
                if name.hasSuffix(".lproj") {
                    let language = String(name.dropLast(".lproj".count))
                    if language != "Base" && !language.isEmpty { found.insert(language) }
                } else {
                    walk(url)
                }
            }
        }
        walk(app)
        return found.sorted()
    }

    private static func isCatalog(_ path: String) -> Bool { AssetName.fileExtension(of: path) == catalogExtension }

    /// `"Menus/Menu.xcstrings"` -> (`"Menus/"`, `"Menu"`).
    private static func split(_ path: String) -> (directory: String, table: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let file = parts.last ?? path
        let table = String(file.dropLast(catalogExtension.count + 1))
        return (parts.dropLast().map { $0 + "/" }.joined(), table)
    }
}
