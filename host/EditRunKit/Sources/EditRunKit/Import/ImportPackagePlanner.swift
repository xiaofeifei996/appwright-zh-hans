import Foundation

/// Which packages a best-effort import asks for: a parsed `Package.swift`'s direct dependencies (at their pinned
/// versions when SwiftPM pinned them), else every GitHub pin in a SwiftPM `Package.resolved`.
enum ImportPackagePlanner {
    struct Outcome {
        var requests: [PackageRequest] = []
        var warnings: [ImportReport.Warning] = []
    }

    /// One pin from a SwiftPM `Package.resolved` (format 1, 2 or 3).
    struct Pin: Equatable {
        let location: String
        let version: String?
    }

    static func plan(_ tree: ImportTree) -> Outcome {
        let pins = resolvedPath(tree).flatMap { try? tree.read($0) }.map(Self.pins(from:)) ?? []
        var outcome = Outcome()
        if let path = manifestPath(tree) {
            do {
                let source = String(decoding: try tree.read(path), as: UTF8.self)
                let manifest = try PackageManifest.parse(source)
                for dependency in manifest.dependencies { add(dependency, pins: pins, to: &outcome) }
                return outcome
            } catch {
                outcome.warnings.append(.packageManifestUnreadable(describe(error)))
            }
        }
        for pin in pins { add(pin, to: &outcome) }
        return outcome
    }

    private static func add(_ dependency: PackageManifest.Dependency, pins: [Pin], to outcome: inout Outcome) {
        guard let identity = try? PackageURL.normalize(dependency.url) else {
            outcome.warnings.append(.packageNotOnGitHub(dependency.url))
            return
        }
        let pinned = pins.first { (try? PackageURL.normalize($0.location)) == identity }?.version
            .flatMap(SemanticVersion.init(tag:)).map { VersionRequirement.exact($0).syntax }
        switch (pinned, dependency.requirement) {
        case (let version?, _): append(PackageRequest(url: identity.canonicalURL, version: version), to: &outcome)
        case (nil, .versions(let requirement)): append(PackageRequest(url: identity.canonicalURL, version: requirement.syntax), to: &outcome)
        case (nil, .unsupported): outcome.warnings.append(.packageWithoutVersion(dependency.url))
        }
    }

    private static func add(_ pin: Pin, to outcome: inout Outcome) {
        guard let identity = try? PackageURL.normalize(pin.location) else {
            outcome.warnings.append(.packageNotOnGitHub(pin.location))
            return
        }
        guard let version = pin.version.flatMap(SemanticVersion.init(tag:)) else {
            outcome.warnings.append(.packageWithoutVersion(pin.location))
            return
        }
        append(PackageRequest(url: identity.canonicalURL, version: VersionRequirement.exact(version).syntax), to: &outcome)
    }

    private static func append(_ request: PackageRequest, to outcome: inout Outcome) {
        guard !outcome.requests.contains(where: { $0.url == request.url }) else { return }
        outcome.requests.append(request)
    }

    // MARK: Finding the files

    /// The folder SwiftPM files are looked for in: the root, else the single top folder.
    private static func bases(_ tree: ImportTree) -> [String] {
        [""] + (ImportMapper.singleTopFolder(tree).map { ["\($0)/"] } ?? [])
    }

    private static func manifestPath(_ tree: ImportTree) -> String? {
        for base in bases(tree) {
            let names = tree.files.map(\.path).filter { $0.hasPrefix(base) }.map { String($0.dropFirst(base.count)) }
                .filter { !$0.contains("/") }
            if let name = ManifestSelector.select(from: names) { return base + name }
        }
        return nil
    }

    /// `Package.resolved` beside the manifest, else the first one Xcode keeps in a project or workspace.
    private static func resolvedPath(_ tree: ImportTree) -> String? {
        for base in bases(tree) where tree.contains(base + "Package.resolved") { return base + "Package.resolved" }
        let xcode = [".xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
                     ".xcworkspace/xcshareddata/swiftpm/Package.resolved"]
        return tree.files.map(\.path).first { path in
            xcode.contains { suffix in
                guard path.hasSuffix(suffix) else { return false }
                let folder = path.dropLast(suffix.count)
                return !folder.isEmpty && !folder.hasSuffix("/")
            }
        }
    }

    // MARK: Parsing

    static func pins(from data: Data) -> [Pin] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let list = (root["pins"] as? [[String: Any]]) ?? ((root["object"] as? [String: Any])?["pins"] as? [[String: Any]]) ?? []
        return list.compactMap { entry in
            guard let location = (entry["location"] as? String) ?? (entry["repositoryURL"] as? String) else { return nil }
            return Pin(location: location, version: (entry["state"] as? [String: Any])?["version"] as? String)
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? PackageManifestError { return error.message }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
