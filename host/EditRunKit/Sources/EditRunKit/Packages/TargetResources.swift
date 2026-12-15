import Foundation

/// One file of a target's resource bundle: where it is, and where it lands inside `<Package>_<Target>.bundle`.
public struct ResolvedResource: Equatable, Sendable {
    public let source: URL
    /// A `/`-separated path relative to the bundle root, made of plain components.
    public let destination: String
    /// From a `.copy` rule (kept as it is) rather than `.process` (flattened, catalogs compiled).
    public let isCopy: Bool
}

/// Reads a target's `resources:` rules into the files to ship. Package contents are untrusted and end up inside the
/// app, so this is strict: a rule path stays inside the target folder, passes through no symbolic link, and has no hidden
/// or `.`/`..` component; links and hidden files found while walking are skipped; every file has a known type or sits in
/// an `.lproj` folder; and nothing can land outside the bundle or on another file's path.
enum TargetResources {
    /// The file kinds a resource may have: what an asset can be, plus anything inside `<lang>.lproj`.
    private static let typeHint = "png, jpg, json, txt, strings, stringsdict, xcstrings, mp3, ttf, pdf and the other asset types, or anything inside an .lproj folder"
    private static let maxDepth = 12
    private static let maxNameBytes = 255

    private struct Candidate {
        let source: URL
        let destination: String
        let isCopy: Bool
        /// Path relative to the target folder, for messages.
        let origin: String
    }

    static func resolve(target: PackageManifest.Target, directory: URL, limits: PackageLimits) throws -> [ResolvedResource] {
        guard target.hasResources else { return [] }
        func reject(_ reason: String) -> TargetRejection { TargetRejection(target: target.name, reason: reason) }
        var candidates: [Candidate] = []
        var bytes = 0
        for rule in target.resources {
            let components = try components(of: rule.path, reject: reject)
            let root = try walkPath(components, from: directory, reject: reject)
            let (isDirectory, rootSize) = try kind(of: root, rule: rule.path, reject: reject)
            let isCopy: Bool
            if case .copy = rule { isCopy = true } else { isCopy = false }
            let files: [(url: URL, relative: [String])]
            if isDirectory {
                files = try listFiles(in: root, prefix: components, rule: rule.path, reject: reject)
            } else {
                files = [(root, components)]
                bytes += rootSize
            }
            for file in files {
                let relative = file.relative
                let origin = relative.joined(separator: "/")
                if TargetValidator.covered(origin, by: target.exclude) { continue }
                if TargetValidator.isResource(origin) {
                    throw reject("it has resources (asset catalogs, storyboards, shaders), and resources aren't supported")
                }
                guard isAllowed(relative) else {
                    throw reject("the resource file \(origin) has a type that isn't supported (use \(typeHint))")
                }
                let name = relative.last!
                let destination: String
                if isCopy {
                    // `.copy("Data")` keeps `Data/…`; `.copy("one.json")` is just `one.json`.
                    destination = (isDirectory ? Array(relative.dropFirst(components.count - 1)) : [name]).joined(separator: "/")
                } else if let lproj = relative.dropLast().last(where: { $0.hasSuffix(".lproj") }) {
                    destination = lproj + "/" + name
                } else {
                    destination = name
                }
                for part in destination.split(separator: "/") where !isSafeName(String(part)) {
                    throw reject("the resource file \(origin) has a name that can't go in an app bundle")
                }
                if isDirectory { bytes += (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int) ?? 0 }
                candidates.append(Candidate(source: file.url, destination: destination, isCopy: isCopy, origin: origin))
                if candidates.count > limits.resourceFiles { throw reject("it has more than \(limits.resourceFiles) resource files") }
                if bytes > limits.resourceBytes { throw reject("its resource files are larger than \(limits.resourceBytes >> 20) MB") }
            }
        }
        try rejectClashes(candidates, reject: reject)
        return candidates.sorted { $0.destination < $1.destination }
            .map { ResolvedResource(source: $0.source, destination: $0.destination, isCopy: $0.isCopy) }
    }

    // MARK: Paths

    /// The rule's path as components: relative, plain, and not hidden. A trailing `/` is allowed.
    private static func components(of path: String, reject: (String) -> TargetRejection) throws -> [String] {
        var parts = path.components(separatedBy: "/")
        if parts.count > 1, parts.last == "" { parts.removeLast() }
        let bad = path.hasPrefix("/") || parts.isEmpty
            || parts.contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.hasPrefix(".") || !isSafeName($0) || $0.contains("\\") }
        guard !bad else { throw reject("the resource path \"\(path)\" isn't a plain path inside the target's folder") }
        return parts
    }

    /// Walks `components` below `directory`, refusing any symbolic link on the way.
    private static func walkPath(_ components: [String], from directory: URL, reject: (String) -> TargetRejection) throws -> URL {
        var url = directory
        var walked: [String] = []
        for component in components {
            url.appendPathComponent(component)
            walked.append(component)
            guard let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType else {
                throw reject("the resource path \(walked.joined(separator: "/")) doesn't exist")
            }
            if type == .typeSymbolicLink { throw reject("the resource path \(walked.joined(separator: "/")) is a symbolic link, which isn't supported") }
        }
        return url
    }

    private static func kind(of url: URL, rule: String, reject: (String) -> TargetRejection) throws -> (isDirectory: Bool, size: Int) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        switch attributes?[.type] as? FileAttributeType {
        case .typeDirectory?: return (true, 0)
        case .typeRegular?: return (false, (attributes?[.size] as? Int) ?? 0)
        default: throw reject("the resource path \(rule) isn't a file or folder")
        }
    }

    /// Regular files below `root`, skipping hidden entries and symbolic links, with their path relative to the target.
    private static func listFiles(in root: URL, prefix: [String], rule: String,
                                  reject: (String) -> TargetRejection) throws -> [(url: URL, relative: [String])] {
        let fm = FileManager.default
        var found: [(URL, [String])] = []
        func walk(_ directory: URL, _ relative: [String]) throws {
            guard relative.count - prefix.count <= maxDepth else { throw reject("the resource folder \(rule) is nested too deeply") }
            for name in try fm.contentsOfDirectory(atPath: directory.path).sorted() where !name.hasPrefix(".") {
                let url = directory.appendingPathComponent(name)
                switch try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType {
                case .typeDirectory?: try walk(url, relative + [name])
                case .typeRegular?: found.append((url, relative + [name]))
                default: continue  // links, sockets, devices
                }
            }
        }
        do { try walk(root, prefix) } catch let error as TargetRejection { throw error } catch {
            throw reject("the resource folder \(rule) can't be read")
        }
        return found
    }

    // MARK: Checks

    private static func isAllowed(_ relative: [String]) -> Bool {
        if relative.dropLast().contains(where: { $0.hasSuffix(".lproj") }) { return true }
        return AssetKind(fileName: relative.last ?? "") != nil
    }

    /// One path component that is safe to create in an app bundle: no control characters, not too long, not empty.
    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= maxNameBytes && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0 == "/" }
    }

    /// Two files that land on one path (compared ignoring case, as the volume does), or a file where another needs a folder.
    private static func rejectClashes(_ candidates: [Candidate], reject: (String) -> TargetRejection) throws {
        var byPath: [String: Candidate] = [:]
        for candidate in candidates {
            let key = candidate.destination.lowercased()
            if let other = byPath[key] {
                throw reject("the resource files \(other.origin) and \(candidate.origin) would both be \(candidate.destination) in the bundle")
            }
            byPath[key] = candidate
        }
        for candidate in candidates {
            let parts = candidate.destination.lowercased().split(separator: "/").map(String.init)
            for end in 1..<max(parts.count, 1) {
                if let file = byPath[parts[..<end].joined(separator: "/")] {
                    throw reject("the resource file \(file.origin) would be a file where \(candidate.origin) needs a folder")
                }
            }
        }
    }
}
