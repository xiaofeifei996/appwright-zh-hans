import Foundation

/// One package in a project, as the Packages screen and the agent's summary show it.
public struct InstalledPackage: Equatable, Sendable {
    /// The manifest's name (the repository name when its sources aren't on the device).
    public let name: String
    public let url: String
    public let tag: String
    /// Short license name from the LICENSE file; nil when there is none or the sources aren't on the device.
    public let license: String?
    /// Library products that can be built here.
    public let products: [String]
    /// The products whose modules the app's sources import.
    public let usedProducts: [String]
    /// The module names to `import` to use the products (a product's targets), in product order; empty when the
    /// sources aren't on the device.
    public let modules: [String]
    /// Added by the user or agent (removable), as opposed to pulled in by another package.
    public let isRoot: Bool
    /// The root's version requirement in tool syntax (`from: 1.2.0`); nil for a dependency.
    public let requirement: String?

    public init(name: String, url: String, tag: String, license: String?, products: [String], usedProducts: [String],
                modules: [String], isRoot: Bool, requirement: String?) {
        self.name = name; self.url = url; self.tag = tag; self.license = license; self.products = products
        self.usedProducts = usedProducts; self.modules = modules; self.isRoot = isRoot; self.requirement = requirement
    }
}

public struct PackageManagerError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }

    static func describing(_ error: any Error) -> PackageManagerError {
        switch error {
        case let e as PackageManagerError: e
        case let e as PackageSourceError: PackageManagerError(e.message)
        case let e as PackageResolverError: PackageManagerError(e.message)
        case let e as TargetRejection: PackageManagerError(e.message)
        case let e as PackageManifestError: PackageManagerError(e.message)
        case let e as PackagesResolvedError: PackageManagerError(e.message)
        case let e as PackageArchiveError: PackageManagerError(e.message)
        case is CancellationError: PackageManagerError(PackageSourceError.cancelled.message)
        default: PackageManagerError(error.localizedDescription)
        }
    }
}

/// Adds, removes, updates and lists a project's packages. `Packages.resolved` in the project folder is the only state:
/// it changes only when a whole operation succeeds, so a failed add leaves the earlier packages exactly as they were.
public actor PackageManager {
    private let projectDirectory: URL
    private let source: any PackageSource
    private let store: PackageSourceStore
    private var isBusy = false

    public init(projectDirectory: URL, source: any PackageSource, store: PackageSourceStore) {
        self.projectDirectory = projectDirectory; self.source = source; self.store = store
    }

    /// Resolves `url` (and what it needs) and pins it. `version` is tool syntax (`1.2.3`, `from: 1.2.0`, …); nil takes the
    /// newest release.
    public func add(url: String, version: String?,
                    progress: @escaping @Sendable (PackageProgress) -> Void = { _ in }) async throws -> InstalledPackage {
        try await exclusively {
            let identity = try PackageURL.normalize(url)
            let requirement: VersionRequirement
            if let version, !version.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let parsed = VersionRequirement.parse(version) else {
                    throw PackageManagerError("\"\(version)\" isn't a version. Use 1.2.3, from: 1.2.0 or 1.0.0..<2.0.0.")
                }
                requirement = parsed
            } else {
                progress(.resolving)
                guard let newest = try await source.tags(of: identity).map(\.version).max() else {
                    throw PackageSourceError.noReleases(identity)
                }
                requirement = .upToNextMajor(from: newest)
            }
            let current = try PackagesResolved.load(from: projectDirectory)
            let roots = try Self.roots(of: current, excluding: identity.canonicalURL)
                + [PackageResolver.Root(identity: identity, requirement: requirement)]
            let updated = try await resolve(roots, into: current, progress: progress)
                .absorbingRequirement(identity.canonicalURL, requirement)
            try updated.save(to: projectDirectory)
            guard let added = installed(in: updated, imports: []).first(where: { $0.url == identity.canonicalURL }) else {
                throw PackageManagerError("\(identity.id) was added but can't be found.")
            }
            return added
        }
    }

    /// Drops a package the user added, and every package only it needed. No network. It waits for no one: while an add or
    /// update is in flight it is refused, because that operation would write the pins back with the package still in them.
    public func remove(name: String) async throws {
        try await exclusively {
            let current = try PackagesResolved.load(from: projectDirectory)
            let all = installed(in: current, imports: [])
            guard let match = all.first(where: { Self.matches($0, name) }) else {
                throw PackageManagerError("There's no package named \(name).")
            }
            guard match.isRoot else {
                let needers = all.filter { current.pin(for: $0.url) != nil && (current.pin(for: $0.url)?.dependencies.contains(match.url) ?? false) }
                throw PackageManagerError("\(match.name) is needed by \(needers.map(\.name).joined(separator: ", ")); remove that instead.")
            }
            try current.removing(match.url).save(to: projectDirectory)
        }
    }

    /// Re-resolves every root against the newest releases its requirement allows.
    @discardableResult
    public func update(progress: @escaping @Sendable (PackageProgress) -> Void = { _ in }) async throws -> [InstalledPackage] {
        try await exclusively {
            let current = try PackagesResolved.load(from: projectDirectory)
            guard !current.requirements.isEmpty else { return [] }
            progress(.resolving)
            let roots = try Self.roots(of: current, excluding: nil)
            var updated = try await resolve(roots, into: current, progress: progress)
            for root in roots { updated = updated.absorbingRequirement(root.identity.canonicalURL, root.requirement) }
            try updated.save(to: projectDirectory)
            return installed(in: updated, imports: [])
        }
    }

    /// Roots first, then what they pulled in. Reads only `Packages.resolved` and the source cache.
    public func list(imports: Set<String> = []) throws -> [InstalledPackage] {
        installed(in: try Self.wrap { try PackagesResolved.load(from: projectDirectory) }, imports: imports)
    }

    // MARK: Pieces

    private func exclusively<T>(_ body: () async throws -> T) async throws -> T {
        guard !isBusy else { throw PackageManagerError("Packages are already being changed.") }
        isBusy = true
        defer { isBusy = false }
        do { return try await body() } catch { throw PackageManagerError.describing(error) }
    }

    private static func wrap<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch { throw PackageManagerError.describing(error) }
    }

    private static func roots(of resolved: PackagesResolved, excluding url: String?) throws -> [PackageResolver.Root] {
        try resolved.requirements.filter { $0.url != url }.map { requirement in
            guard let identity = try? PackageURL.normalize(requirement.url), let parsed = VersionRequirement.parse(requirement.version) else {
                throw PackagesResolvedError.damaged
            }
            return PackageResolver.Root(identity: identity, requirement: parsed)
        }
    }

    private func resolve(_ roots: [PackageResolver.Root], into current: PackagesResolved,
                         progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> PackagesResolved {
        let inspector = StorePackageInspector(source: source, store: store, progress: progress)
        let resolution = try await PackageResolver(inspector: inspector).resolve(roots: roots)
        return PackagesResolved(requirements: current.requirements, pins: []).absorbingPins(of: resolution)
    }

    private func installed(in resolved: PackagesResolved, imports: Set<String>) -> [InstalledPackage] {
        resolved.pins.map { pin in
            let identity = try? PackageURL.normalize(pin.url)
            let tag = SemanticVersion(tag: pin.tag).map { PackageTag(name: pin.tag, version: $0, commit: pin.commit) }
            let entry = identity.flatMap { id in tag.flatMap { store.existingEntry(for: id, tag: $0) } }
            let manifest = entry.flatMap { try? store.manifest(in: $0.directory) }
            let used = pin.products.filter { product in
                manifest?.products.first { $0.name == product }?.targets
                    .contains { manifest?.target(named: $0).map { imports.contains($0.moduleName) } ?? false } ?? false
            }
            var modules: [String] = []
            for product in pin.products {
                for target in manifest?.products.first(where: { $0.name == product })?.targets ?? [] {
                    if let module = manifest?.target(named: target)?.moduleName, !modules.contains(module) { modules.append(module) }
                }
            }
            let requirement = resolved.requirement(for: pin.url)
            return InstalledPackage(name: manifest?.name ?? identity?.repo ?? pin.url, url: pin.url, tag: pin.tag,
                                    license: entry.flatMap { PackageLicense.name(inDirectory: $0.directory) },
                                    products: pin.products, usedProducts: used, modules: modules, isRoot: requirement != nil,
                                    requirement: requirement?.version)
        }
    }

    private static func matches(_ package: InstalledPackage, _ name: String) -> Bool {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        let repo = package.url.split(separator: "/").last.map { $0.lowercased() } ?? ""
        return [package.name.lowercased(), repo].contains(wanted)
    }
}
