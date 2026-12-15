import Foundation

/// Lays out SwiftPM-style resource bundles (`<Package>_<Target>.bundle`) inside a guest `.app`, where the target's
/// `Bundle.module` accessor looks for them. The files come from untrusted packages, so everything that touches the
/// disk is checked again here: plain path components, regular source files, no clash with another bundle.
enum GuestBundleResources {
    private static let maxNameBytes = 255

    /// Writes every bundle under `app`, one at a time so only one bundle's compiled tables are in memory. Everything
    /// about a bundle is checked before its first file is written: its catalogs compile within the budget (the bundle's
    /// files count against it too), and no two of its final files share a path.
    static func lay(_ specs: [ResourceBundleSpec], into app: URL, appBundleID: String, executableName: String,
                    byteBudget: Int = PackageLimits.standard.resourceBytes) throws {
        guard !specs.isEmpty else { return }
        try validate(specs, executableName: executableName)
        let fm = FileManager.default
        for spec in specs {
            let localization = try compile(spec, byteBudget: byteBudget)
            let copies = spec.files.filter(\.isCopy).map { (path: $0.destination, url: $0.source) }
            let files = localization.copied + copies
            try checkDestinations(spec.directoryName, files.map(\.path) + localization.outputs.map(\.path))
            let bundle = app.appendingPathComponent(spec.directoryName, isDirectory: true)
            try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
            for file in files {
                let target = bundle.appendingPathComponent(file.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: file.url, to: target)
            }
            for output in localization.outputs {
                let target = bundle.appendingPathComponent(output.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try output.data.write(to: target)
            }
            let plist = try PropertyListSerialization.data(fromPropertyList: info(for: spec, appBundleID: appBundleID), format: .xml, options: 0)
            try plist.write(to: bundle.appendingPathComponent("Info.plist"))
        }
    }

    /// The bundle's catalogs, compiled. A failure belongs to the package, not to the project's own files. The compiled
    /// output may use what is left of the byte budget after the bundle's own files.
    private static func compile(_ spec: ResourceBundleSpec, byteBudget: Int) throws -> GuestBundleLocalization.Compilation {
        let inputBytes = spec.files.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.source.path)[.size] as? Int) ?? 0) }
        do {
            return try GuestBundleLocalization.compile(assets: processed(spec), maxOutputBytes: max(0, byteBudget - inputBytes))
        } catch let error as GuestBundleAssembler.Failure {
            throw GuestBundleAssembler.Failure.packageResources(bundle: spec.directoryName, reason: error.errorDescription ?? "\(error)")
        }
    }

    /// The final paths of a bundle (copied, processed and compiled together): no two equal ignoring case, and none a
    /// file where another needs a folder.
    private static func checkDestinations(_ bundle: String, _ paths: [String]) throws {
        var byKey: [String: String] = [:]
        for path in paths {
            let key = path.lowercased()
            if let other = byKey[key] { throw GuestBundleAssembler.Failure.resourceClash(bundle: bundle, first: other, second: path) }
            byKey[key] = path
        }
        for path in paths {
            let parts = path.lowercased().split(separator: "/").map(String.init)
            for end in 1..<max(parts.count, 1) {
                if let file = byKey[parts[..<end].joined(separator: "/")] {
                    throw GuestBundleAssembler.Failure.resourceClash(bundle: bundle, first: file, second: path)
                }
            }
        }
    }

    /// The `.process` files, by destination.
    private static func processed(_ spec: ResourceBundleSpec) -> [(path: String, url: URL)] {
        spec.files.filter { !$0.isCopy }.map { (path: $0.destination, url: $0.source) }
    }

    static func info(for spec: ResourceBundleSpec, appBundleID: String) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleIdentifier": "\(appBundleID).\(identifierPart(spec.package)).\(identifierPart(spec.target))",
            "CFBundleName": spec.target,
            "CFBundlePackageType": "BNDL",
            "CFBundleInfoDictionaryVersion": "6.0",
        ]
        if let region = spec.defaultLocalization { info["CFBundleDevelopmentRegion"] = region }
        return info
    }

    /// A reverse-DNS component: ASCII letters, digits and hyphens. Only the identifier is sanitised; the folder keeps its name.
    static func identifierPart(_ name: String) -> String {
        let mapped = String(String.UnicodeScalarView(name.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-") ? scalar : "-"
        }))
        return mapped.isEmpty ? "x" : mapped
    }

    // MARK: Checks

    private static func validate(_ specs: [ResourceBundleSpec], executableName: String) throws {
        var names = Set<String>()
        for spec in specs {
            let name = spec.directoryName
            guard names.insert(name.lowercased()).inserted else { throw GuestBundleAssembler.Failure.duplicateResourceBundle(name) }
            if name.caseInsensitiveCompare(executableName) == .orderedSame { throw GuestBundleAssembler.Failure.assetClashesWithBundle(name) }
            guard isPlainComponent(name) else { throw GuestBundleAssembler.Failure.invalidResourcePath(bundle: name, path: name) }
            var seen = Set<String>()
            for file in spec.files {
                let parts = file.destination.components(separatedBy: "/")
                guard !parts.isEmpty, parts.allSatisfy(isPlainComponent), parts[0].caseInsensitiveCompare("Info.plist") != .orderedSame else {
                    throw GuestBundleAssembler.Failure.invalidResourcePath(bundle: name, path: file.destination)
                }
                guard seen.insert(file.destination.lowercased()).inserted else {
                    throw GuestBundleAssembler.Failure.invalidResourcePath(bundle: name, path: file.destination)
                }
                guard (try? FileManager.default.attributesOfItem(atPath: file.source.path)[.type] as? FileAttributeType) == .typeRegular else {
                    throw GuestBundleAssembler.Failure.unreadableResource(bundle: name, path: file.destination)
                }
            }
        }
    }

    private static func isPlainComponent(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".") && part.utf8.count <= maxNameBytes
            && !part.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
    }
}
