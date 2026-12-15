import Foundation

public struct TargetRejection: Error, Equatable, Sendable {
    public let target: String
    public let reason: String

    public init(target: String, reason: String) { self.target = target; self.reason = reason }

    public var message: String { "\(target) can't be built: \(reason)." }
}

/// A target that passed validation, with the files to compile.
public struct ValidatedTarget: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case swift
        /// Header-only C: compiled by importing its headers through a generated module map, never by a C compiler.
        case headerOnlyC
    }
    public let target: PackageManifest.Target
    public let kind: Kind
    public let directory: URL
    /// Swift files for a Swift target, sorted by path; empty for a C shim.
    public let sourceFiles: [URL]
    public let includeDirectory: URL?
    /// Header file names under `includeDirectory` (shim only), sorted.
    public let headers: [String]
    /// The files the target's `resources:` rules put in its resource bundle, sorted by destination.
    public var resources: [ResolvedResource] = []
}

/// A product of another package that the closure needs.
public struct ExternalDependency: Equatable, Sendable {
    public let product: String
    /// The package named in `.product(name:package:)`; nil for a bare string that isn't a local target.
    public let package: String?
    public init(product: String, package: String?) { self.product = product; self.package = package }
}

public struct ValidatedClosure: Equatable, Sendable {
    /// The package's own targets the products need, dependencies first.
    public let targets: [ValidatedTarget]
    public let external: [ExternalDependency]
}

public enum TargetValidator {
    private static let sourceFolders = ["Sources", "Source", "src", "srcs"]
    private static let nativeExtensions: Set<String> = ["c", "m", "mm", "cpp", "cc", "cxx", "c++", "h", "hpp", "hh", "s"]
    private static let resourceExtensions: Set<String> = ["xib", "storyboard", "metal"]
    private static let resourceFolderSuffixes = [".xcassets", ".xcdatamodeld", ".xcdatamodel"]
    private static let nativeReason = "it has C, C++ or Objective-C code (only Swift packages work)"

    /// Validates the closure of targets reachable from the library `products` of `manifest`, whose sources are under `root`.
    public static func validate(manifest: PackageManifest, root: URL, products: [String],
                                limits: PackageLimits = .standard) throws -> ValidatedClosure {
        var order: [ValidatedTarget] = []
        var external: [ExternalDependency] = []
        var done = Set<String>()
        var visiting: [String] = []

        func visit(_ name: String) throws {
            if done.contains(name) { return }
            if visiting.contains(name) {
                throw TargetRejection(target: name, reason: "targets depend on each other in a cycle (\((visiting + [name]).joined(separator: " → ")))")
            }
            guard let target = manifest.target(named: name) else {
                throw TargetRejection(target: name, reason: "it isn't declared in Package.swift")
            }
            visiting.append(name)
            let validated = try validate(target, root: root, limits: limits)
            for dependency in target.dependencies {
                switch dependency {
                case .target(let local): try visit(local)
                case .byName(let n):
                    if manifest.target(named: n) != nil { try visit(n) } else { addExternal(.init(product: n, package: nil)) }
                case .product(let product, let package): addExternal(.init(product: product, package: package))
                }
            }
            visiting.removeLast()
            done.insert(name)
            order.append(validated)
        }
        func addExternal(_ e: ExternalDependency) { if !external.contains(e) { external.append(e) } }

        for productName in products {
            guard let product = manifest.products.first(where: { $0.name == productName && $0.kind == .library }) else {
                throw TargetRejection(target: productName, reason: "\(manifest.name) has no library product named \(productName)")
            }
            for name in product.targets { try visit(name) }
        }
        return ValidatedClosure(targets: order, external: external)
    }

    // MARK: One target

    private static func validate(_ target: PackageManifest.Target, root: URL, limits: PackageLimits) throws -> ValidatedTarget {
        func reject(_ reason: String) -> TargetRejection { TargetRejection(target: target.name, reason: reason) }
        switch target.kind {
        case .regular: break
        case .executable: throw reject("it's an executable, not a library")
        case .test: throw reject("it's a test target")
        case .binary: throw reject("it's a prebuilt binary framework")
        case .macro: throw reject("it's a macro, and macros can't be built here")
        case .plugin: throw reject("it's a build plugin")
        case .systemLibrary: throw reject("it's a system library target")
        }
        if let why = target.settings.unsupported.first { throw reject(why) }
        if target.usesPlugins { throw reject("it uses a build plugin") }

        let directory = try sourceDirectory(of: target, root: root)
        let files = try listFiles(in: directory, target: target)

        if files.contains(where: { isResource($0) }) { throw reject("it has resources (asset catalogs, storyboards, shaders), and resources aren't supported") }

        let resources = try TargetResources.resolve(target: target, directory: directory, limits: limits)

        let swift = files.filter { ($0 as NSString).pathExtension.lowercased() == "swift" }
        let native = files.filter { nativeExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let hasInclude = files.contains { $0.hasPrefix("include/") }

        if native.isEmpty && !hasInclude && target.publicHeadersPath == nil && !target.hasCSettings {
            guard !swift.isEmpty else { throw reject("it has no Swift source files") }
            return ValidatedTarget(target: target, kind: .swift, directory: directory,
                                   sourceFiles: swift.map { directory.appendingPathComponent($0) }, includeDirectory: nil, headers: [],
                                   resources: resources)
        }
        var shim = try headerOnlyShim(target, directory: directory, files: files, swift: swift, native: native, reject: reject)
        shim.resources = resources
        return shim
    }

    private static func headerOnlyShim(_ target: PackageManifest.Target, directory: URL, files: [String], swift: [String], native: [String],
                                       reject: (String) -> TargetRejection) throws -> ValidatedTarget {
        let cFiles = native.filter { ($0 as NSString).pathExtension.lowercased() == "c" }
        let headers = native.filter { ($0 as NSString).pathExtension.lowercased() == "h" }
        let allowedPublicPath = target.publicHeadersPath == nil || target.publicHeadersPath == "include"
        guard swift.isEmpty, !target.hasCSettings, allowedPublicPath, !cFiles.isEmpty, !headers.isEmpty,
              native.count == cFiles.count + headers.count, headers.allSatisfy({ $0.hasPrefix("include/") }) else {
            throw reject(nativeReason)
        }
        for file in cFiles {
            guard let text = try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8), onlyIncludes(text) else {
                throw reject(nativeReason)
            }
        }
        let names = headers.map { String($0.dropFirst("include/".count)) }.sorted()
        // Each name is written inside quotes in the generated module map, so it must not be able to close them, start a
        // new declaration or name a file outside the target.
        guard names.allSatisfy(isSafeHeaderPath) else {
            throw reject("a header file name has characters a module map can't safely carry (letters, digits and . _ + - only)")
        }
        return ValidatedTarget(target: target, kind: .headerOnlyC, directory: directory, sourceFiles: [],
                               includeDirectory: directory.appendingPathComponent("include"), headers: names)
    }

    private static let headerNameCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._+-")

    /// A header path relative to `include/`: `/`-separated components of `[A-Za-z0-9._+-]`, none empty, `.` or `..`.
    static func isSafeHeaderPath(_ path: String) -> Bool {
        let components = path.components(separatedBy: "/")
        return components.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".."
                && part.unicodeScalars.allSatisfy { headerNameCharacters.contains($0) && $0.isASCII }
        }
    }

    /// A target name becomes a folder name under `Sources/`: one plain component, with no separators or control characters.
    static func isSafeTargetName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
    }

    /// True when `text` is nothing but `#include` lines, comments and blanks.
    static func onlyIncludes(_ text: String) -> Bool {
        var stripped = text
        while let open = stripped.range(of: "/*") {
            guard let close = stripped.range(of: "*/", range: open.upperBound..<stripped.endIndex) else { return false }
            stripped.replaceSubrange(open.lowerBound..<close.upperBound, with: " ")
        }
        return stripped.components(separatedBy: .newlines).allSatisfy { raw in
            let line = (raw.range(of: "//").map { String(raw[..<$0.lowerBound]) } ?? raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return true }
            guard line.hasPrefix("#") else { return false }
            let directive = line.dropFirst().trimmingCharacters(in: .whitespaces)
            return directive.hasPrefix("include") && directive.dropFirst("include".count).trimmingCharacters(in: .whitespaces).first.map { $0 == "\"" || $0 == "<" } == true
        }
    }

    // MARK: Files

    private static func sourceDirectory(of target: PackageManifest.Target, root: URL) throws -> URL {
        let fm = FileManager.default
        let base = root.standardizedFileURL
        func contains(_ url: URL) -> Bool { url.standardizedFileURL.path == base.path || url.standardizedFileURL.path.hasPrefix(base.path + "/") }
        guard isSafeTargetName(target.name) else { throw TargetRejection(target: target.name, reason: "its name can't be a folder name") }
        if let path = target.path {
            let url = base.appendingPathComponent(path)
            guard contains(url) else { throw TargetRejection(target: target.name, reason: "its path points outside the package") }
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw TargetRejection(target: target.name, reason: "its path \(path) doesn't exist")
            }
            return url.standardizedFileURL
        }
        for folder in sourceFolders {
            let url = base.appendingPathComponent(folder).appendingPathComponent(target.name)
            var isDirectory: ObjCBool = false
            guard contains(url) else { throw TargetRejection(target: target.name, reason: "its source folder is outside the package") }
            if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { return url.standardizedFileURL }
        }
        throw TargetRejection(target: target.name, reason: "it has no source folder (looked in Sources/\(target.name))")
    }

    /// Relative paths of the target's files, sorted, after `exclude` and `sources`; `.docc` folders and hidden files are skipped.
    private static func listFiles(in directory: URL, target: PackageManifest.Target) throws -> [String] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                                         options: [.skipsHiddenFiles]) else { return [] }
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().path
        var files: [String] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolved.hasPrefix(base + "/") else { continue }
            let relative = String(resolved.dropFirst(base.count + 1))
            if values?.isDirectory == true && url.lastPathComponent.hasSuffix(".docc") { walker.skipDescendants(); continue }
            if values?.isDirectory == true && covered(relative, by: target.exclude) { walker.skipDescendants(); continue }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            if relative.components(separatedBy: "/").contains(where: { $0.hasSuffix(".docc") }) { continue }
            if covered(relative, by: target.exclude) { continue }
            if let sources = target.sources, !covered(relative, by: sources) { continue }
            files.append(relative)
        }
        return files.sorted()
    }

    static func covered(_ relative: String, by entries: [String]) -> Bool {
        entries.contains { entry in
            let e = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            return relative == e || relative.hasPrefix(e + "/")
        }
    }

    static func isResource(_ relative: String) -> Bool {
        let components = relative.components(separatedBy: "/")
        if components.dropLast().contains(where: { c in resourceFolderSuffixes.contains { c.hasSuffix($0) } }) { return true }
        return resourceExtensions.contains((relative as NSString).pathExtension.lowercased())
    }
}
