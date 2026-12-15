import Foundation

/// The asset path rule: 1 to `maxDepth` components separated by `/`, each a plain name (`AssetName.isPlainName`), where
/// only the last component of a file needs an allowed extension. Folders may contain dots (`fr.lproj`).
///
/// Everything here is pure string work over the caller's view of what exists, so the checks that guard the `.app` layout
/// (traversal, reserved top-level names, file/folder shadowing, case clashes) are testable without a disk.
public enum AssetPath {
    public static let maxDepth = 4

    public struct ValidatedFolder: Equatable, Sendable {
        /// The path to use: existing folders keep their spelling.
        public let path: String
        public let isExisting: Bool
    }

    /// Top-level names the app bundle owns. Compared case-insensitively.
    private static let reservedNames = ["info.plist", "_codesignature", "frameworks"]

    public static func validate(_ path: String, existingFiles: [String], existingFolders: [String], swiftFiles: [String],
                                executableName: String?) -> Result<AssetName.Validated, ToolInputError> {
        let components: [String]
        switch splitAndCheck(path, executableName: executableName) {
        case .failure(let error): return .failure(error)
        case .success(let parts): components = parts
        }
        // `Info.plist` reports as reserved (checked in splitAndCheck) before its extension is judged.
        let last = components[components.count - 1]
        guard let kind = AssetKind(fileName: last) else {
            let allowed = AssetKind.extensions.keys.sorted().joined(separator: ", ")
            return .failure(ToolInputError("\"\(path)\" needs one of these extensions: \(allowed)."))
        }
        let index = Index(files: existingFiles, folders: existingFolders)
        let resolved: [String]
        switch index.resolvePrefix(of: components, path: path) {
        case .failure(let error): return .failure(error)
        case .success(let parts): resolved = parts
        }
        let full = (resolved + [last]).joined(separator: "/")
        if index.hasFolder(full) {
            return .failure(ToolInputError("\"\(path)\" is a folder, so a file can't use that path."))
        }
        if components.count == 1, swiftFiles.contains(where: { same($0, last) }) {
            return .failure(ToolInputError("\"\(path)\" clashes with a Swift file of the same name."))
        }
        let existing = index.file(full)
        return .success(AssetName.Validated(name: existing ?? full, kind: kind, isOverwrite: existing != nil))
    }

    public static func validateFolder(_ path: String, existingFiles: [String], existingFolders: [String], swiftFiles: [String],
                                      executableName: String?) -> Result<ValidatedFolder, ToolInputError> {
        let components: [String]
        switch splitAndCheck(path, executableName: executableName) {
        case .failure(let error): return .failure(error)
        case .success(let parts): components = parts
        }
        let index = Index(files: existingFiles, folders: existingFolders)
        let full = components.joined(separator: "/")
        if let file = index.file(full) {
            return .failure(ToolInputError("\"\(path)\" is a file (\(file)), so a folder can't use that path."))
        }
        // The folder itself resolves like any prefix, so an existing one keeps its spelling.
        switch index.resolvePrefix(of: components + [""], path: path) {
        case .failure(let error): return .failure(error)
        case .success(let parts):
            let resolved = parts.joined(separator: "/")
            if components.count == 1, swiftFiles.contains(where: { same($0, full) }) {
                return .failure(ToolInputError("\"\(path)\" clashes with a Swift file of the same name."))
            }
            return .success(ValidatedFolder(path: resolved, isExisting: index.hasFolder(resolved)))
        }
    }

    /// Whether `name` is one the app bundle owns at its root: the executable, `Info.plist`, `_CodeSignature`, `Frameworks`
    /// or a package `*.bundle`. Case-insensitive. The assembler repeats this check on what it copies.
    public static func isReservedTopLevel(_ name: String, executableName: String?) -> Bool {
        let lowered = name.lowercased()
        return reservedNames.contains(lowered) || lowered.hasSuffix(".bundle") || executableName.map { same($0, name) } == true
    }

    // MARK: Shared checks

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// Splits on `/` and applies the component rules plus the reserved top-level names.
    private static func splitAndCheck(_ path: String, executableName: String?) -> Result<[String], ToolInputError> {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...maxDepth).contains(components.count) else {
            return .failure(ToolInputError("\"\(path)\" must have 1 to \(maxDepth) parts separated by \"/\"."))
        }
        guard components.allSatisfy(AssetName.isPlainName) else {
            return .failure(ToolInputError("\"\(path)\" is not a valid asset path. Each part needs 1 to \(AssetName.maxLength) letters, digits, "
                + "underscores, dots or hyphens, starting with a letter, digit or underscore. No empty parts, \".\" or \"..\"."))
        }
        guard !isReservedTopLevel(components[0], executableName: executableName) else {
            return .failure(ToolInputError("\"\(components[0])\" is a reserved name at the top level of the app (\"\(path)\"). "
                + "Put it in a folder or pick another name."))
        }
        return .success(components)
    }

    /// The caller's view of the tree, with the folders implied by file paths included.
    private struct Index {
        let files: [String]
        let folders: [String]

        init(files: [String], folders: [String]) {
            self.files = files
            var all = Set(folders)
            for file in files {
                let parts = file.split(separator: "/").map(String.init)
                for end in 1..<max(parts.count, 1) { all.insert(parts[..<end].joined(separator: "/")) }
            }
            self.folders = Array(all)
        }

        func file(_ path: String) -> String? { files.first { same($0, path) } }
        func hasFolder(_ path: String) -> Bool { folders.contains { same($0, path) } }

        /// Every parent component (all but the last) in the spelling of the existing folder, failing if a parent is a file.
        /// An empty last component, as `validateFolder` passes, resolves the whole path as parents.
        func resolvePrefix(of components: [String], path: String) -> Result<[String], ToolInputError> {
            var resolved: [String] = []
            for component in components.dropLast() {
                let candidate = (resolved + [component]).joined(separator: "/")
                if let file = file(candidate) {
                    return .failure(ToolInputError("\"\(path)\" needs \"\(file)\" to be a folder, but it is a file."))
                }
                let existing = folders.first { same($0, candidate) }
                resolved.append(existing.map { String($0.split(separator: "/").last ?? "") } ?? component)
            }
            return .success(resolved)
        }
    }
}
