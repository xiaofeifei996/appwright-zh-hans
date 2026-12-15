import Foundation

/// What the agent's package tools need from the package manager. `PackageManager` is the real one; tests use a fake.
public protocol AgentPackageManaging: Sendable {
    func add(url: String, version: String?, progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> InstalledPackage
    func remove(name: String) async throws
    func list(imports: Set<String>) async throws -> [InstalledPackage]
}

extension PackageManager: AgentPackageManaging {}

/// Where packages come from and are cached on this device; makes one manager per project.
public struct PackageSetup: Sendable {
    public let source: any PackageSource
    public let store: PackageSourceStore
    public init(source: any PackageSource, store: PackageSourceStore) { self.source = source; self.store = store }

    public func manager(projectDirectory: URL) -> PackageManager {
        PackageManager(projectDirectory: projectDirectory, source: source, store: store)
    }

    /// The real GitHub source over guarded fetches, caching extracted sources under `caches/Packages`.
    public static func github(fetcher: any AssetFetching, resolver: any HostResolving, caches: URL) -> PackageSetup {
        PackageSetup(source: GitHubPackageSource(fetch: GuardedFetch(fetcher: fetcher, resolver: resolver)),
                     store: PackageSourceStore(root: caches.appendingPathComponent("Packages")))
    }
}

/// One package of the project as kept in `agent.json`: where it came from, which version is pinned, what it offers.
public struct PackageRecord: Codable, Equatable, Sendable {
    public let url: String
    public let tag: String
    public let products: [String]
    public init(url: String, tag: String, products: [String]) { self.url = url; self.tag = tag; self.products = products }
    public init(_ package: InstalledPackage) { self.init(url: package.url, tag: package.tag, products: package.products) }
}
