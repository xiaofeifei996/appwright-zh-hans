import Foundation

/// Any other Swift repo: every Swift file flattened to the top, assets found by type, the rest counted.
extension ImportMapper {
    /// Folders whose contents never enter a project.
    private static let excludedFolders: Set<String> = [".build", ".git", "pods", "carthage", "deriveddata"]
    private static let excludedFolderSuffixes = [".xcodeproj", ".xcworkspace", ".playground"]
    /// Folders Xcode treats as one item: their files are counted, never imported as assets.
    private static let opaqueFolderSuffixes = [".xcassets", ".bundle", ".framework", ".xcframework", ".xcdatamodeld",
                                               ".xcmappingmodel", ".scnassets", ".docc"]
    private static let resourceFolders: Set<String> = ["resources", "assets"]

    static func bestEffort(_ tree: ImportTree, context: ImportContext) throws(ImportError) -> ImportMapping {
        var report = ImportReport()
        var skipped = ImportSkipCounter()
        var swift: [ImportTree.File] = []
        var candidates: [ImportAssetPlanner.Candidate] = []
        // A zip's wrapper folder is the project itself: its name ("Contests", "Foo.playground") never excludes it.
        let wrapper = singleTopFolder(tree)
        for file in tree.files {
            let components = file.path.split(separator: "/").map(String.init)
            let inside = wrapper == nil ? components[...] : components.dropFirst()
            guard let last = components.last, !isExcluded(Array(inside)), !isManifest(last) else { continue }
            if inside.count == 1, !last.hasSuffix(ImportNames.swiftSuffix), isRepoDoc(last) {
                skipped.add(file.path, as: .repoDocs)
            } else if inside.dropLast().contains(where: isOpaque) {
                skipped.add(file.path)
            } else if last.hasSuffix(ImportNames.swiftSuffix) {
                swift.append(file)
            } else if AssetKind(fileName: last) == nil {
                skipped.add(file.path)
            } else {
                candidates.append(candidate(file, components: components))
            }
        }
        let notUTF8 = Set(try nonUTF8Sources(swift, in: tree))
        report.skips += swift.filter { notUTF8.contains($0.path) }.map { .init(path: $0.path, reason: .invalidContents) }
        let sources = flattenedSources(swift.filter { !notUTF8.contains($0.path) }, report: &report)
        guard !sources.isEmpty else { throw .noSwiftSources }
        report.warnings += try entryPointWarnings(sources, tree: tree)

        let assets = ImportAssetPlanner(tree: tree, limits: context.limits, sourceNames: sources.map(\.name)).plan(candidates)
        report.renames += assets.renames
        report.skips += assets.skips
        if assets.outsideResources > 0 { report.warnings.append(.assetsOutsideResources(assets.outsideResources)) }
        report.skippedByKind = skipped.counts
        let packages = ImportPackagePlanner.plan(tree)
        report.warnings += packages.warnings
        report.sourceCount = sources.count
        report.assetCount = assets.files.count
        report.packageCount = packages.requests.count

        let name = projectName(tree, context: context)
        let plan = ImportPlan(shape: .bestEffort, name: name, displayName: name, bundleID: nil, icon: nil, template: .blank,
                              build: BuildSettings.default.withSDKVersion(context.defaultSDKVersion), allowedDomains: [], origin: context.origin, sources: sources,
                              assets: assets.files, assetOrder: assets.files.map(\.name), packagesResolved: nil, notes: nil,
                              packages: packages.requests)
        return ImportMapping(plan: plan, report: report)
    }

    /// Hidden files and anything under an excluded or hidden folder.
    private static func isExcluded(_ components: [String]) -> Bool {
        components.contains { $0.hasPrefix(".") } || components.dropLast().contains { folder in
            let lower = folder.lowercased()
            // Test targets: `Tests`, `tests` or a name ending in `Tests`; case matters, so `Contests/` is not one.
            let isTests = folder == "tests" || folder.hasSuffix("Tests")
            return isTests || excludedFolders.contains(lower) || excludedFolderSuffixes.contains { lower.hasSuffix($0) }
        }
    }

    private static let repoDocPrefixes = ["readme", "changelog", "contributing", "license", "licence"]

    /// A repo's own docs at its top level: about the repo, not content for the app.
    private static func isRepoDoc(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return repoDocPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func isOpaque(_ folder: String) -> Bool {
        let lower = folder.lowercased()
        return opaqueFolderSuffixes.contains { lower.hasSuffix($0) }
    }

    /// SwiftPM manifests and pins, which feed packages rather than sources.
    static func isManifest(_ fileName: String) -> Bool {
        fileName == "Package.swift" || fileName == "Package.resolved"
            || (fileName.hasPrefix("Package@swift-") && fileName.hasSuffix(ImportNames.swiftSuffix))
    }

    /// Under `Resources/` or `Assets/` the path below that folder is kept; anything else goes to the top.
    private static func candidate(_ file: ImportTree.File, components: [String]) -> ImportAssetPlanner.Candidate {
        if let index = components.dropLast().firstIndex(where: { resourceFolders.contains($0.lowercased()) }) {
            return .init(path: file.path, size: file.size, desired: components[(index + 1)...].joined(separator: "/"), keepsFolders: true)
        }
        return .init(path: file.path, size: file.size, desired: components[components.count - 1], keepsFolders: false)
    }

    /// Every Swift file at the top level, in path order. A clash (ignoring case) takes its parent folder as a prefix,
    /// then a number. Every changed name is reported.
    private static func flattenedSources(_ files: [ImportTree.File], report: inout ImportReport) -> [ImportPlan.File] {
        var accepted: [ImportPlan.File] = []
        var taken = Set<String>()
        for file in files {
            let components = file.path.split(separator: "/").map(String.init)
            let original = components[components.count - 1]
            let base = ImportNames.sourceName(original)
            var candidates = [base]
            if components.count > 1 { candidates.append(ImportNames.prefix(components[components.count - 2]) + "_" + base) }
            let name = ImportNames.unique(candidates, taken: taken)
            taken.insert(ImportNames.collisionKey(name))
            accepted.append(.init(name: name, path: file.path))
            if name != original { report.renames.append(.init(from: file.path, to: name)) }
        }
        return accepted
    }

    private static func entryPointWarnings(_ sources: [ImportPlan.File], tree: ImportTree) throws(ImportError) -> [ImportReport.Warning] {
        var entries: [String] = []
        for source in sources {
            let isMain = ImportNames.lastComponent(source.path).lowercased() == "main.swift"
            guard let data = try? tree.read(source.path) else { throw .unreadable(source.path) }
            if isMain || EntryPointScanner.hasMainAttribute(String(decoding: data, as: UTF8.self)) { entries.append(source.name) }
        }
        switch entries.count {
        case 0: return [.noEntryPoint]
        case 1: return []
        default: return [.multipleEntryPoints(entries)]
        }
    }
}

/// Finds an `@main` attribute at the start of a line, outside a `//` comment.
enum EntryPointScanner {
    static func hasMainAttribute(_ source: String) -> Bool {
        source.split(whereSeparator: \.isNewline).contains { raw in
            let line = raw.drop { $0 == " " || $0 == "\t" }
            guard line.hasPrefix("@main") else { return false }
            guard let next = line.dropFirst(5).first else { return true }
            return !(next.isLetter || next.isNumber || next == "_")
        }
    }
}
