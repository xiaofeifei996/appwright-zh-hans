import Foundation

/// Maps an import tree to a project plan and a report. Pure: every read goes through the tree.
public enum ImportMapper {
    /// The asset caps: per file and per project.
    public struct Limits: Equatable, Sendable {
        public let fileBytes: Int
        public let projectBytes: Int
        public init(fileBytes: Int, projectBytes: Int) { self.fileBytes = fileBytes; self.projectBytes = projectBytes }
        public static let standard = Limits(fileBytes: AssetLimits.downloadBytes, projectBytes: AssetLimits.projectBytes)
    }

    static let manifestName = SourceArchive.manifestName
    static let assetsFolder = ProjectAssetStore.folderName
    static let defaultName = "Imported Project"

    public static func map(_ tree: ImportTree, context: ImportContext) -> Result<ImportMapping, ImportError> {
        Result { () throws(ImportError) -> ImportMapping in
            if let mapping = try shareSource(tree, context: context) { return mapping }
            return try bestEffort(tree, context: context)
        }
    }

    // MARK: Share Source

    /// The folder holding `project.json` (empty for the root, else `Top/`), when the tree has the Share Source shape.
    static func manifestBase(_ tree: ImportTree) -> String? {
        if tree.contains(manifestName) { return "" }
        guard let top = singleTopFolder(tree) else { return nil }
        return tree.contains("\(top)/\(manifestName)") ? "\(top)/" : nil
    }

    /// The one folder every file sits under, if there is one.
    static func singleTopFolder(_ tree: ImportTree) -> String? {
        let tops = Set(tree.files.map { $0.path.split(separator: "/", maxSplits: 1).count == 2 ? String($0.path.split(separator: "/")[0]) : "" })
        guard tops.count == 1, let top = tops.first, !top.isEmpty else { return nil }
        return top
    }

    private static func shareSource(_ tree: ImportTree, context: ImportContext) throws(ImportError) -> ImportMapping? {
        guard let base = manifestBase(tree),
              let data = try? tree.read(base + manifestName),
              let manifest = try? JSONDecoder().decode(SharedProjectManifest.self, from: data),
              manifest.hasManifestMarker else { return nil }
        let relative = tree.files.map { (file: $0, rest: String($0.path.dropFirst(base.count))) }
        let flatSwift = relative.filter { !$0.rest.contains("/") && $0.rest.hasSuffix(ImportNames.swiftSuffix) && !$0.rest.hasPrefix(".") }
        guard !flatSwift.isEmpty else { return nil }

        var report = ImportReport()
        report.warnings += manifest.droppedFields.map(ImportReport.Warning.manifestFieldIgnored)
        let notUTF8 = Set(try nonUTF8Sources(flatSwift.map(\.file), in: tree))
        report.skips += flatSwift.filter { notUTF8.contains($0.file.path) }.map { .init(path: $0.file.path, reason: .invalidContents) }
        let readable = flatSwift.filter { !notUTF8.contains($0.file.path) }
        guard !readable.isEmpty else { throw .noSwiftSources }
        let sources = orderedSources(readable.map { ($0.rest, $0.file.path) }, order: manifest.fileOrder ?? [], report: &report)
        let assetPrefix = assetsFolder + "/"
        let candidates = relative.filter { $0.rest.hasPrefix(assetPrefix) }.map {
            ImportAssetPlanner.Candidate(path: $0.file.path, size: $0.file.size, desired: String($0.rest.dropFirst(assetPrefix.count)),
                                         keepsFolders: true)
        }
        let assets = ImportAssetPlanner(tree: tree, limits: context.limits, sourceNames: sources.map(\.name)).plan(candidates)
        report.renames += assets.renames
        report.skips += assets.skips

        let resolved = carried(base + PackagesResolved.fileName, in: tree, report: &report) { data in
            (try? JSONDecoder().decode(PackagesResolved.self, from: data)) == nil ? .invalidContents : nil
        }
        let notes = carried(base + ProjectNotes.fileName, in: tree, report: &report) {
            $0.count > ProjectNotes.maxBytes ? .tooLarge(limit: ProjectNotes.maxBytes) : nil
        }

        let handled = Set(flatSwift.map(\.file.path) + candidates.map(\.path) + [base + manifestName, base + PackagesResolved.fileName,
                                                                                    base + ProjectNotes.fileName])
        var skipped = ImportSkipCounter()
        for file in tree.files where !handled.contains(file.path) { skipped.add(file.path) }
        report.skippedByKind = skipped.counts

        let name = (try? ProjectStore.validName(manifest.name)) ?? projectName(tree, context: context)
        let assetNames = assets.files.map(\.name)
        var assetOrder: [String] = []
        for n in manifest.assetOrder ?? [] where assetNames.contains(n) && !assetOrder.contains(n) { assetOrder.append(n) }
        assetOrder += assetNames.filter { !assetOrder.contains($0) }.sorted()
        let plan = ImportPlan(
            shape: .shareSource, name: name,
            displayName: (try? ProjectStore.validName(manifest.displayName ?? "")) ?? name,
            bundleID: manifest.bundleID, icon: manifest.icon, template: manifest.template,
            build: sanitized(manifest.build ?? .default, defaultSDKVersion: context.defaultSDKVersion, report: &report),
            allowedDomains: sanitized(domains: manifest.allowedDomains ?? [], report: &report),
            origin: context.origin ?? manifest.origin,
            sources: sources, assets: assets.files, assetOrder: assetOrder,
            packagesResolved: resolved, notes: notes, packages: [])
        report.sourceCount = sources.count
        report.assetCount = assets.files.count
        return ImportMapping(plan: plan, report: report)
    }

    /// Sources in `order` first, then the rest sorted; invalid or clashing names are sanitized and reported.
    private static func orderedSources(_ files: [(name: String, path: String)], order: [String],
                                       report: inout ImportReport) -> [ImportPlan.File] {
        let byName = Dictionary(files.map { ($0.name, $0.path) }, uniquingKeysWith: { a, _ in a })
        var names: [String] = []
        for name in order where byName[name] != nil && !names.contains(name) { names.append(name) }
        names += byName.keys.filter { !names.contains($0) }.sorted()
        var accepted: [ImportPlan.File] = []
        for name in names {
            let path = byName[name]!
            let taken = Set(accepted.map { ImportNames.collisionKey($0.name) })
            if (try? ProjectStore.validateFileName(name, existing: accepted.map(\.name))) != nil {
                accepted.append(.init(name: name, path: path))
                continue
            }
            let fixed = ImportNames.unique([ImportNames.sourceName(name)], taken: taken)
            accepted.append(.init(name: fixed, path: path))
            report.renames.append(.init(from: path, to: fixed))
        }
        return accepted
    }

    /// `path` when the tree has it and `problem` finds nothing wrong with its bytes; otherwise nil, with a skip when it exists.
    private static func carried(_ path: String, in tree: ImportTree, report: inout ImportReport,
                                problem: (Data) -> ImportReport.SkipReason?) -> String? {
        guard tree.contains(path) else { return nil }
        guard let data = try? tree.read(path) else {
            report.skips.append(.init(path: path, reason: .unreadable))
            return nil
        }
        if let reason = problem(data) {
            report.skips.append(.init(path: path, reason: reason))
            return nil
        }
        return path
    }

    // MARK: Shared

    /// Swift files whose bytes aren't UTF-8: the editor and compiler can't use them, so they are skipped and reported.
    static func nonUTF8Sources(_ files: [ImportTree.File], in tree: ImportTree) throws(ImportError) -> [String] {
        var invalid: [String] = []
        for file in files {
            guard let data = try? tree.read(file.path) else { throw .unreadable(file.path) }
            if String(data: data, encoding: .utf8) == nil { invalid.append(file.path) }
        }
        return invalid
    }

    static func projectName(_ tree: ImportTree, context: ImportContext) -> String {
        for candidate in [context.name, singleTopFolder(tree), context.fallbackName].compactMap({ $0 }) {
            if let name = try? ProjectStore.validName(candidate) { return name }
        }
        return defaultName
    }

    /// Settings from an archive, with flags the build would refuse dropped and reported.
    private static func sanitized(_ build: BuildSettings, defaultSDKVersion: String, report: inout ImportReport) -> BuildSettings {
        var kept: [String] = [], dropped: [String] = []
        for flag in build.customFlags {
            let ok = BuildSettings.isValidFlagName(flag) && flag.count <= BuildSettings.maxFlagLength
                && !kept.contains(flag) && kept.count < BuildSettings.maxFlagCount
            if ok { kept.append(flag) } else { dropped.append(flag) }
        }
        if !dropped.isEmpty { report.warnings.append(.invalidFlagsDropped(dropped)) }
        var copy = build
        copy.customFlags = kept
        if !isValidSDKVersion(build.sdkVersion) {
            report.warnings.append(.invalidSDKVersionReplaced(build.sdkVersion, with: defaultSDKVersion))
            copy.sdkVersion = defaultSDKVersion
        }
        return copy
    }

    /// `\d+(\.\d+){0,2}`, ASCII digits only. Whether the version is installed or cataloged is decided at build time.
    static func isValidSDKVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (1...3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    private static func sanitized(domains: [String], report: inout ImportReport) -> [String] {
        var kept: [String] = [], dropped: [String] = []
        for raw in domains {
            guard case .success(let domain) = NetworkDomain.parse(raw) else { dropped.append(raw); continue }
            if !kept.contains(domain.value) { kept.append(domain.value) }
        }
        if !dropped.isEmpty { report.warnings.append(.invalidDomainsDropped(dropped)) }
        return kept
    }
}
