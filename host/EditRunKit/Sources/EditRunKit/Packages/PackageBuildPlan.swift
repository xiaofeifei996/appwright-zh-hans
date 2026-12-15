import Foundation

/// One pinned package, extracted on disk, as the planner sees it.
public struct PackageBuildInput: Sendable {
    public let identity: PackageIdentity
    public let tag: PackageTag
    public let directory: URL
    public let manifest: PackageManifest
    /// Library products that can be built here (from the pin).
    public let products: [String]
    public let dependencies: [PackageIdentity]

    public init(identity: PackageIdentity, tag: PackageTag, directory: URL, manifest: PackageManifest,
                products: [String], dependencies: [PackageIdentity]) {
        self.identity = identity; self.tag = tag; self.directory = directory; self.manifest = manifest
        self.products = products; self.dependencies = dependencies
    }
}

public enum PackageBuildPlanError: Error, Equatable, Sendable {
    case rejected(TargetRejection)
    case missingPackage(requirer: String, name: String)
    case missingProduct(package: String, product: String)
    case cycle([String])
    case duplicateModule(String, [String])

    public var message: String {
        switch self {
        case .rejected(let rejection): rejection.message
        case .missingPackage(let requirer, let name): "\(requirer) needs \(name), which isn't one of the project's packages."
        case .missingProduct(let package, let product): "\(package) has no library product \(product) that can be built here."
        case .cycle(let path): "Packages depend on each other in a cycle (\(path.joined(separator: " → ")))."
        case .duplicateModule(let module, let owners): "More than one package provides a module named \(module) (\(owners.joined(separator: ", ")))."
        }
    }
}

/// One module to build: a Swift target compiled to a `.swiftmodule` and `.o`, or a header-only C shim whose
/// directory is a generated module map beside its headers.
public struct PackageBuildStep: Equatable, Sendable {
    /// The manifest's name for the package, for messages ("WordKit failed to compile").
    public let package: String
    public let identity: String
    public let tag: String
    public let module: String
    public let kind: ValidatedTarget.Kind
    public let key: String
    /// `<cache>/<key>/`: holds the products and the `.complete` marker.
    public let directory: URL
    /// The extracted package, for mapping diagnostics back to `<package>/<path>`.
    public let packageRoot: URL
    public let sources: [URL]
    /// A shim's headers, copied beside its module map.
    public let includeDirectory: URL?
    public let headers: [String]
    public let swiftVersion: Int
    /// Frontend flags from the target's `swiftSettings`.
    public let settings: [String]
    /// Directories of every module this one needs, transitively, in build order.
    public let importPaths: [String]
    /// `-Xcc` flags for every header-only C shim this one needs, transitively.
    public let clangFlags: [String]
    /// The target's resource bundle; its accessor is the last of `sources`, written by the runner before compiling.
    public var resourceBundle: ResourceBundleSpec?

    public var moduleFile: URL { directory.appendingPathComponent("\(module).swiftmodule") }
    public var objectFile: URL { directory.appendingPathComponent("\(module).o") }
    public var moduleMap: URL { directory.appendingPathComponent("module.modulemap") }
    public var marker: URL { directory.appendingPathComponent(".complete") }

    /// The frontend argv for a Swift step: one call emits the module and the object.
    public func arguments(env: BuildEnvironment) throws -> [String] {
        try BuildArgs.module(sources: sources, moduleName: module, swiftVersion: swiftVersion, settings: settings + clangFlags,
                             importPaths: importPaths, env: env, objectOut: objectFile.path, moduleOut: moduleFile.path)
    }
}

/// The ordered modules a build needs from packages, and what the app's own compile and link take from them.
public struct PackageBuildPlan: Equatable, Sendable {
    /// Dependencies first.
    public let steps: [PackageBuildStep]

    public var isEmpty: Bool { steps.isEmpty }
    private var swiftSteps: [PackageBuildStep] { steps.filter { $0.kind == .swift } }
    /// `-I` directories for the app's compile.
    public var appImportPaths: [String] { swiftSteps.map(\.directory.path) }
    /// `-Xcc` flags for the app's compile: its imports' modules may expose a shim's headers.
    public var appClangFlags: [String] { steps.filter { $0.kind == .headerOnlyC }.flatMap(Self.clangFlags(for:)) }
    public var objectPaths: [String] { swiftSteps.map(\.objectFile.path) }
    /// What the app's `SourceDigest` folds in so a package change invalidates the reused executable.
    public var digestSalt: [String] { steps.map(\.key) }
    /// The resource bundles to lay out in the app, in build order.
    public var resourceBundles: [ResourceBundleSpec] { steps.compactMap(\.resourceBundle) }

    static func clangFlags(for shim: PackageBuildStep) -> [String] {
        ["-Xcc", "-fmodule-map-file=\(shim.moduleMap.path)", "-Xcc", "-I\(shim.directory.path)"]
    }
}

extension PackageBuildPlan {
    private struct Node: Hashable { let package: PackageIdentity; let target: String }
    private struct Closure { let products: [String]; let validated: ValidatedClosure }

    /// Plans the modules the app's `imports` reach through the pinned `packages`. Nothing imported means no steps.
    public static func make(imports: Set<String>, packages: [PackageBuildInput], env: BuildEnvironment,
                            cacheRoot: URL, accessorSource: @escaping @Sendable (String) -> String = ResourceAccessor.source(bundleName:)) throws -> PackageBuildPlan {
        let byID = Dictionary(packages.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        var wanted: [PackageIdentity: [String]] = [:]
        for package in packages {
            for product in package.manifest.products where product.kind == .library && package.products.contains(product.name) {
                let modules = product.targets.compactMap { package.manifest.target(named: $0)?.moduleName }
                if modules.contains(where: imports.contains) { wanted[package.identity, default: []].append(product.name) }
            }
        }
        guard !wanted.isEmpty else { return PackageBuildPlan(steps: []) }

        let closures = try settle(&wanted, byID: byID, order: packages.map(\.identity))
        let order = try topologicalOrder(packages: packages, closures: closures, byID: byID)
        return PackageBuildPlan(steps: try steps(for: order, closures: closures, byID: byID, env: env, cacheRoot: cacheRoot,
                                                 accessorSource: accessorSource))
    }

    /// Adds the products other packages' closures need until nothing changes; returns each package's closure.
    private static func settle(_ wanted: inout [PackageIdentity: [String]], byID: [PackageIdentity: PackageBuildInput],
                               order: [PackageIdentity]) throws -> [PackageIdentity: Closure] {
        var closures: [PackageIdentity: Closure] = [:]
        var changed = true
        while changed {
            changed = false
            for id in order {
                guard let products = wanted[id], let package = byID[id], closures[id]?.products != products else { continue }
                let validated: ValidatedClosure
                do { validated = try TargetValidator.validate(manifest: package.manifest, root: package.directory, products: products) }
                catch let rejection as TargetRejection { throw PackageBuildPlanError.rejected(rejection) }
                closures[id] = Closure(products: products, validated: validated)
                for need in validated.external {
                    let provider = try provider(of: need, for: package, byID: byID)
                    guard provider.manifest.products.contains(where: { $0.name == need.product && $0.kind == .library }),
                          provider.products.contains(need.product) else {
                        throw PackageBuildPlanError.missingProduct(package: provider.manifest.name, product: need.product)
                    }
                    if !(wanted[provider.identity] ?? []).contains(need.product) {
                        wanted[provider.identity, default: []].append(need.product)
                        changed = true
                    }
                }
            }
        }
        return closures
    }

    private static func provider(of need: ExternalDependency, for package: PackageBuildInput,
                                 byID: [PackageIdentity: PackageBuildInput]) throws -> PackageBuildInput {
        guard let dependency = package.manifest.dependency(for: need), let identity = try? PackageURL.normalize(dependency.url),
              let provider = byID[identity] else {
            throw PackageBuildPlanError.missingPackage(requirer: package.manifest.name, name: need.package ?? need.product)
        }
        return provider
    }

    /// The nodes each target needs: its package's local targets, and the targets of the products it takes from other packages.
    private static func edges(of node: Node, byID: [PackageIdentity: PackageBuildInput],
                              closures: [PackageIdentity: Closure]) throws -> [Node] {
        guard let package = byID[node.package], let target = package.manifest.target(named: node.target) else { return [] }
        var result: [Node] = []
        func external(_ need: ExternalDependency) throws {
            let provider = try provider(of: need, for: package, byID: byID)
            let product = provider.manifest.products.first { $0.name == need.product && $0.kind == .library }
            result += (product?.targets ?? []).map { Node(package: provider.identity, target: $0) }
        }
        for dependency in target.dependencies {
            switch dependency {
            case .target(let name): result.append(Node(package: node.package, target: name))
            case .byName(let name):
                if package.manifest.target(named: name) != nil { result.append(Node(package: node.package, target: name)) }
                else { try external(ExternalDependency(product: name, package: nil)) }
            case .product(let name, let owner): try external(ExternalDependency(product: name, package: owner))
            }
        }
        return result
    }

    private static func topologicalOrder(packages: [PackageBuildInput], closures: [PackageIdentity: Closure],
                                         byID: [PackageIdentity: PackageBuildInput]) throws -> [Node] {
        var done = Set<Node>()
        var visiting: [Node] = []
        var order: [Node] = []
        func visit(_ node: Node) throws {
            if done.contains(node) { return }
            if let at = visiting.firstIndex(of: node) {
                throw PackageBuildPlanError.cycle((visiting[at...] + [node]).map { "\($0.package.repo)/\($0.target)" })
            }
            visiting.append(node)
            for next in try edges(of: node, byID: byID, closures: closures) { try visit(next) }
            visiting.removeLast()
            done.insert(node)
            order.append(node)
        }
        for package in packages {
            for target in closures[package.identity]?.validated.targets ?? [] { try visit(Node(package: package.identity, target: target.target.name)) }
        }
        return order
    }

    private static func steps(for order: [Node], closures: [PackageIdentity: Closure], byID: [PackageIdentity: PackageBuildInput],
                              env: BuildEnvironment, cacheRoot: URL,
                              accessorSource: (String) -> String) throws -> [PackageBuildStep] {
        var built: [Node: PackageBuildStep] = [:]
        var modules: [String: String] = [:]
        var steps: [PackageBuildStep] = []
        for node in order {
            guard let package = byID[node.package],
                  let validated = closures[node.package]?.validated.targets.first(where: { $0.target.name == node.target }) else { continue }
            let module = validated.target.moduleName
            if let owner = modules[module], owner != node.package.id {
                throw PackageBuildPlanError.duplicateModule(module, [owner, node.package.id].sorted())
            }
            modules[module] = node.package.id

            // Everything this module needs, transitively, in build order.
            var needed = Set<Node>()
            func collect(_ n: Node) throws { for e in try edges(of: n, byID: byID, closures: closures) where needed.insert(e).inserted { try collect(e) } }
            try collect(node)
            let dependencies = order.filter(needed.contains).compactMap { built[$0] }
            let settings = validated.target.settings.flags.flatMap { $0 }
            let swiftVersion = package.manifest.languageMode(for: validated.target)
            let bundle = try resourceBundle(of: validated, package: package, accessorSource: accessorSource)
            let key = SourceDigest.compute(files: try resourceDigestFiles(validated), salt: [
                package.identity.id, package.tag.name, package.tag.commit ?? "-", validated.target.name,
                validated.kind == .swift ? "swift" : "shim", validated.headers.joined(separator: ","),
                env.compilerID, env.sdkVersion, env.triple, String(swiftVersion), settings.joined(separator: "\n"),
                bundle?.directoryName ?? "-", bundle?.accessorSource ?? "-", bundle?.defaultLocalization ?? "-",
            ] + dependencies.map(\.key))
            let directory = cacheRoot.appendingPathComponent(key)
            var step = PackageBuildStep(
                package: package.manifest.name, identity: package.identity.id, tag: package.tag.name, module: module,
                kind: validated.kind, key: key, directory: directory, packageRoot: package.directory,
                sources: validated.sourceFiles + (validated.kind == .swift && bundle != nil ? [directory.appendingPathComponent(ResourceAccessor.fileName)] : []),
                includeDirectory: validated.includeDirectory, headers: validated.headers,
                swiftVersion: swiftVersion, settings: settings,
                importPaths: dependencies.filter { $0.kind == .swift }.map(\.directory.path),
                clangFlags: dependencies.filter { $0.kind == .headerOnlyC }.flatMap(PackageBuildPlan.clangFlags(for:)))
            step.resourceBundle = bundle
            built[node] = step
            steps.append(step)
        }
        return steps
    }

    /// The bundle a target with resources ships. The names become a folder name in the app and are embedded in the
    /// accessor, so they must be plain.
    private static func resourceBundle(of validated: ValidatedTarget, package: PackageBuildInput,
                                       accessorSource: (String) -> String) throws -> ResourceBundleSpec? {
        guard !validated.resources.isEmpty else { return nil }
        let name = package.manifest.name
        guard TargetValidator.isSafeTargetName(name) else {
            throw PackageBuildPlanError.rejected(TargetRejection(target: validated.target.name, reason: "the package's name can't be a folder name"))
        }
        let bundle = ResourceBundleSpec(package: name, target: validated.target.name, files: validated.resources,
                                        defaultLocalization: package.manifest.defaultLocalization, accessorSource: "")
        return ResourceBundleSpec(package: name, target: bundle.target, files: bundle.files,
                                  defaultLocalization: bundle.defaultLocalization, accessorSource: accessorSource(bundle.directoryName))
    }

    /// The resource files as digest input: how each is laid out, and what it holds.
    private static func resourceDigestFiles(_ validated: ValidatedTarget) throws -> [(name: String, contents: Data)] {
        try validated.resources.map { file in
            guard let data = try? Data(contentsOf: file.source) else {
                throw PackageBuildPlanError.rejected(TargetRejection(target: validated.target.name, reason: "the resource file \(file.destination) can't be read"))
            }
            return ((file.isCopy ? "copy:" : "process:") + file.destination, data)
        }
    }
}
