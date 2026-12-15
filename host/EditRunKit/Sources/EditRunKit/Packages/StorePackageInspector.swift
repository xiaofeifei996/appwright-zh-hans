import Foundation

/// What the manager is doing, for the progress line.
public enum PackageProgress: Equatable, Sendable {
    case resolving
    case downloading(String)
    case checking(String)
}

/// Inspects packages from the on-device source cache, downloading what's missing: the real `PackageInspecting`.
struct StorePackageInspector: PackageInspecting {
    let source: any PackageSource
    let store: PackageSourceStore
    let progress: @Sendable (PackageProgress) -> Void

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] { try await source.tags(of: identity) }

    func inspect(_ identity: PackageIdentity, tag: PackageTag) async throws -> PackageInspection {
        if store.existingEntry(for: identity, tag: tag) == nil { progress(.downloading(identity.id)) }
        let entry = try await store.ensure(identity, tag: tag, from: source)
        progress(.checking(identity.id))
        let manifest = try store.manifest(in: entry.directory)
        var usable: [String] = []
        var unusable: [String: String] = [:]
        var external: [ExternalDependency] = []
        for product in manifest.products where product.kind == .library {
            do {
                let closure = try TargetValidator.validate(manifest: manifest, root: entry.directory, products: [product.name])
                usable.append(product.name)
                for need in closure.external where !external.contains(need) { external.append(need) }
            } catch let rejection as TargetRejection {
                unusable[product.name] = "\(rejection.target) can't be built: \(rejection.reason)"
            }
        }
        return PackageInspection(manifest: manifest, usableProducts: usable, unusableProducts: unusable, external: external)
    }
}
