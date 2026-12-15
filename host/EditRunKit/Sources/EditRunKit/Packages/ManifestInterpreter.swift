import Foundation

/// Turns the parsed declarations into a `PackageManifest`, evaluating platform and configuration conditions for
/// iOS debug. Reads only the arguments it understands; a malformed one throws `unreadable`.
struct ManifestInterpreter {
    private let source: String
    private var declarations = ManifestParser.Declarations()
    private let toolsVersion: SemanticVersion

    init(source: String) throws {
        self.source = source
        toolsVersion = try Self.toolsVersion(of: source)
    }

    func manifest() throws -> PackageManifest {
        var me = self
        me.declarations = try ManifestParser.parse(source: source)
        return try me.build()
    }

    // MARK: Tools version

    private static func toolsVersion(of source: String) throws -> SemanticVersion {
        let firstLine = source.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        guard firstLine.hasPrefix("//") else { throw PackageManifestError.unreadable("no swift-tools-version line") }
        let body = firstLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
        guard body.hasPrefix("swift-tools-version") else { throw PackageManifestError.unreadable("no swift-tools-version line") }
        var rest = body.dropFirst("swift-tools-version".count).drop { $0 == ":" || $0 == " " }
        let digits = rest.prefix { $0.isNumber || $0 == "." }
        rest = digits
        let parts = digits.split(separator: ".").map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { throw PackageManifestError.unreadable("bad swift-tools-version") }
        let n = parts.compactMap { $0 } + [0, 0]
        let version = SemanticVersion(n[0], n[1], parts.count == 3 ? n[2] : 0)
        guard version <= ManifestLimits.maxToolsVersion else {
            throw PackageManifestError.needsNewerSwift(tools: parts.count >= 2 ? "\(n[0]).\(n[1])" : "\(n[0])")
        }
        return version
    }

    // MARK: Build

    private func build() throws -> PackageManifest {
        guard let packageName = declarations.packageName, let root = declarations.values[packageName],
              case .call(_, let args) = root else { throw fail("no Package value") }
        let name = try string(args.value("name"))
        let products = try array(args.value("products")).map(product)
        let dependencies = try array(args.value("dependencies")).map(dependency)
        let extra = try declarations.allTargetSettings.map { try settings(from: [$0]) }
        let targets = try array(args.value("targets")).map { try target($0, extraSettings: extra) }
        let modeExpr = args.value("swiftLanguageModes") ?? args.value("swiftLanguageVersions")
        let modes = try modeExpr.map { try array($0).map(languageMode) } ?? []
        return PackageManifest(name: name, toolsVersion: toolsVersion, defaultLocalization: try defaultLocalization(args.value("defaultLocalization")),
                               products: products, dependencies: dependencies,
                               targets: targets, languageMode: modes.max())
    }

    private func fail(_ detail: String) -> PackageManifestError { .unreadable(detail) }

    // MARK: Expression helpers

    private func resolve(_ e: ManifestExpr?, depth: Int = 0) throws -> ManifestExpr {
        guard let e else { throw fail("missing argument") }
        guard depth < 16 else { throw fail("value refers to itself") }
        switch e {
        case .name(let n):
            guard let value = declarations.values[n] else { throw fail("unknown name \(n)") }
            return try resolve(value, depth: depth + 1)
        case .binary(let l, "+", let r):
            let (a, b) = (try resolve(l, depth: depth + 1), try resolve(r, depth: depth + 1))
            guard case .array(let x) = a, case .array(let y) = b else { throw fail("unsupported +") }
            return .array(x + y)
        default: return e
        }
    }

    private func string(_ e: ManifestExpr?) throws -> String {
        guard case .string(let value, let interpolated) = try resolve(e), !interpolated else { throw fail("expected a plain string") }
        return value
    }

    private func array(_ e: ManifestExpr?) throws -> [ManifestExpr] {
        guard let e else { return [] }
        guard case .array(let items) = try resolve(e) else { throw fail("expected an array") }
        return items
    }

    private func strings(_ e: ManifestExpr?) throws -> [String] { try array(e).map { try string($0) } }

    /// `.name(args)` or `Type.name(args)` → ("name", args); `.name` → ("name", []).
    private func call(_ e: ManifestExpr) throws -> (name: String, args: [ManifestArgument]) {
        switch try resolve(e) {
        case .call(.member(let n), let args), .call(.access(_, let n), let args): return (n, args)
        case .member(let n), .access(_, let n): return (n, [])
        default: throw fail("expected a call")
        }
    }

    // MARK: Products and dependencies

    private func product(_ e: ManifestExpr) throws -> PackageManifest.Product {
        let (kind, args) = try call(e)
        let k: PackageManifest.Product.Kind
        switch kind {
        case "library": k = .library
        case "executable": k = .executable
        case "plugin": k = .plugin
        default: throw fail("unknown product .\(kind)")
        }
        return PackageManifest.Product(name: try string(args.value("name")), kind: k, targets: try strings(args.value("targets")))
    }

    private func dependency(_ e: ManifestExpr) throws -> PackageManifest.Dependency {
        let (kind, args) = try call(e)
        guard kind == "package" else { throw fail("unknown dependency .\(kind)") }
        if let path = args.value("path") {
            _ = path
            return .init(url: "", requirement: .unsupported("it is a local path dependency, which isn't supported"))
        }
        if args.value("id") != nil {
            return .init(url: "", requirement: .unsupported("it uses a package registry, which isn't supported"))
        }
        let url = try string(args.value("url"))
        if args.value("branch") != nil { return .init(url: url, requirement: .unsupported("it needs a branch, and only released versions are supported")) }
        if args.value("revision") != nil { return .init(url: url, requirement: .unsupported("it needs a revision, and only released versions are supported")) }
        if let from = args.value("from") { return .init(url: url, requirement: .versions(.upToNextMajor(from: try version(from)))) }
        if let exact = args.value("exact") { return .init(url: url, requirement: .versions(.exact(try version(exact)))) }
        guard let spec = args.first(where: { $0.label == nil && $0.value != .string(url, interpolated: false) })?.value else {
            throw fail("dependency without a requirement")
        }
        return .init(url: url, requirement: .versions(try requirement(spec)))
    }

    /// A version literal. A pre-release or build suffix is dropped: only releases are ever picked, and every release of
    /// `1.0.0` sorts above `1.0.0-beta`.
    private func version(_ e: ManifestExpr?) throws -> SemanticVersion {
        let text = try string(e)
        let core = String(text.prefix { $0 != "-" && $0 != "+" })
        guard let v = SemanticVersion(tag: core) else { throw fail("bad version \(text)") }
        return v
    }

    private func requirement(_ e: ManifestExpr) throws -> VersionRequirement {
        switch try resolve(e) {
        case .binary(let l, let op, let r) where op == "..<" || op == "...":
            let lower = try version(l), upper = try version(r)
            let range = VersionRequirement.range(lower, upTo: upper, inclusive: op == "...")
            guard !range.isEmpty else { throw fail("empty version range") }
            return range
        case let call:
            let (kind, args) = try self.call(call)
            switch kind {
            case "upToNextMajor": return .upToNextMajor(from: try version(args.value("from")))
            case "upToNextMinor": return .upToNextMinor(from: try version(args.value("from")))
            case "exact": return .exact(try version(args.first?.value))
            default: throw fail("unknown requirement .\(kind)")
            }
        }
    }

    // MARK: Targets

    private func target(_ e: ManifestExpr, extraSettings: [PackageManifest.Settings]) throws -> PackageManifest.Target {
        let (kindName, args) = try call(e)
        let kind: PackageManifest.Target.Kind
        switch kindName {
        case "target": kind = .regular
        case "executableTarget": kind = .executable
        case "testTarget": kind = .test
        case "binaryTarget": kind = .binary
        case "macro": kind = .macro
        case "plugin": kind = .plugin
        case "systemLibrary": kind = .systemLibrary
        default: throw fail("unknown target .\(kindName)")
        }
        var settings = try self.settings(from: try array(args.value("swiftSettings")))
        for extra in extraSettings {
            settings.flags += extra.flags
            settings.languageMode = settings.languageMode ?? extra.languageMode
            settings.unsupported += extra.unsupported
        }
        let (resources, unsupportedRules) = try resourceRules(args.value("resources"))
        settings.unsupported += unsupportedRules
        return PackageManifest.Target(
            name: try string(args.value("name")), kind: kind,
            dependencies: try array(args.value("dependencies")).compactMap(targetDependency),
            path: try args.value("path").map { try string($0) },
            exclude: try strings(args.value("exclude")),
            sources: try args.value("sources").map { try strings($0) },
            resources: resources,
            publicHeadersPath: try args.value("publicHeadersPath").map { try string($0) },
            hasCSettings: !(try array(args.value("cSettings")) + array(args.value("cxxSettings"))).isEmpty,
            usesPlugins: !(try array(args.value("plugins")).isEmpty),
            settings: settings)
    }

    /// `.process("Resources")` and `.copy("data")`; any other rule, or a `.process` with a `localization:`, is unsupported.
    private func resourceRules(_ e: ManifestExpr?) throws -> (rules: [PackageManifest.ResourceRule], unsupported: [String]) {
        var rules: [PackageManifest.ResourceRule] = []
        var unsupported: [String] = []
        for item in try array(e) {
            let (kind, args) = try call(item)
            switch kind {
            case "process" where args.contains(where: { $0.label == "localization" }):
                unsupported.append("it uses a localized resource rule (.process with localization:), which isn't supported")
            case "process": rules.append(.process(try string(args.first { $0.label == nil }?.value)))
            case "copy": rules.append(.copy(try string(args.first { $0.label == nil }?.value)))
            default: unsupported.append("it uses the resource rule .\(kind), which isn't supported (only .process and .copy)")
            }
        }
        return (rules, unsupported)
    }

    /// `"en"`, `.init("en")` or `LanguageTag("en")`.
    private func defaultLocalization(_ e: ManifestExpr?) throws -> String? {
        guard let e else { return nil }
        if case .call(_, let args) = try resolve(e) { return try string(args.first { $0.label == nil }?.value) }
        return try string(e)
    }

    /// nil when the dependency's platform condition excludes iOS.
    private func targetDependency(_ e: ManifestExpr) throws -> PackageManifest.TargetDependency? {
        if case .string(let name, let interpolated) = try resolve(e), !interpolated { return .byName(name) }
        let (kind, args) = try call(e)
        if let condition = args.value("condition"), try !evaluate(condition: condition) { return nil }
        switch kind {
        case "target": return .target(try string(args.value("name")))
        case "byName": return .byName(try string(args.value("name")))
        case "product": return .product(name: try string(args.value("name")), package: try string(args.value("package")))
        default: throw fail("unknown dependency .\(kind)")
        }
    }

    // MARK: Settings

    private func settings(from items: [ManifestExpr]) throws -> PackageManifest.Settings {
        var result = PackageManifest.Settings()
        for item in items {
            let (kind, args) = try call(item)
            let unconditional = args.filter { $0.label == nil }
            if let condition = args.last(where: { call(ifCondition: $0.value) }) , try !evaluate(condition: condition.value) { continue }
            switch kind {
            case "define":
                result.flags.append(["-D\(try string(unconditional.first?.value))"])
            case "enableUpcomingFeature":
                result.flags.append(["-enable-upcoming-feature", try string(unconditional.first?.value)])
            case "enableExperimentalFeature":
                result.flags.append(["-enable-experimental-feature", try string(unconditional.first?.value)])
            case "swiftLanguageMode", "swiftLanguageVersion":
                guard let mode = unconditional.first?.value else { throw fail("missing language mode") }
                result.languageMode = try languageMode(mode)
            case "unsafeFlags": result.unsupported.append("it uses unsafeFlags")
            case "interoperabilityMode": result.unsupported.append("it uses C++ interoperability")
            case "defaultIsolation":
                let isMainActor: Bool
                if case .access(.name("MainActor"), "self")? = unconditional.first?.value { isMainActor = true } else { isMainActor = false }
                result.flags.append(["-default-isolation", isMainActor ? "MainActor" : "nonisolated"])
            case "strictMemorySafety", "treatAllWarnings", "treatWarning", "enableWarning", "disableWarning":
                break
            default: throw fail("unknown setting .\(kind)")
            }
        }
        return result
    }

    private func call(ifCondition e: ManifestExpr) -> Bool {
        if case .call(.member("when"), _) = e { return true }
        return false
    }

    /// `.when(platforms: [.iOS, …], configuration: .debug)` for an iOS debug build.
    private func evaluate(condition e: ManifestExpr) throws -> Bool {
        let (kind, args) = try call(e)
        guard kind == "when" else { throw fail("unknown condition .\(kind)") }
        if let platforms = args.value("platforms") {
            let names = try array(platforms).map { try call($0).name }
            if !names.contains("iOS") { return false }
        }
        if let configuration = args.value("configuration"), try call(configuration).name != "debug" { return false }
        return true
    }

    /// `.v5`, `.v6`, `.v4_2`, `.version("5")`: only 5 and 6 exist on the bundled compiler, so older modes map to 5.
    private func languageMode(_ e: ManifestExpr) throws -> Int {
        let (kind, args) = try call(e)
        switch kind {
        case "v6": return 6
        case "v5", "v4", "v4_2", "v3": return 5
        case "version":
            let text = try string(args.first?.value)
            return text.hasPrefix("6") ? 6 : 5
        default: throw fail("unknown language mode .\(kind)")
        }
    }
}

private extension Array where Element == ManifestArgument {
    func value(_ label: String) -> ManifestExpr? { first { $0.label == label }?.value }
}
