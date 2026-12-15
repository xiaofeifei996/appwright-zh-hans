import Foundation

public enum ProjectAssetError: Error, Equatable, LocalizedError {
    case notFound(String)
    case invalidPath(String)
    case symlinkInPath(String)
    case alreadyExists(String)
    case moveRejected(String)
    public var errorDescription: String? {
        switch self {
        case .notFound(let name): "No asset named \(name)."
        case .invalidPath(let path): "\"\(path)\" is not a valid asset path."
        case .symlinkInPath(let path): "\"\(path)\" goes through a symbolic link, which assets can't use."
        case .alreadyExists(let path): "\"\(path)\" already exists."
        case .moveRejected(let reason): reason
        }
    }
}

/// A project's `Assets/` folder. Plain value type over a directory; the disk is the only state, so `ProjectStore.load`
/// derives `assetOrder` from `list()` and nothing here needs to touch the manifest.
///
/// Names are relative paths of 1 to `AssetPath.maxDepth` plain-name components. Callers validate policy with `AssetPath`
/// (extensions, reserved names, collisions); this type enforces the invariants that keep every operation inside the folder:
/// plain components only, and nothing ever follows a symlink.
public struct ProjectAssetStore: Sendable {
    public static let folderName = "Assets"
    public static let tempFolderName = ".tmp"

    public let directory: URL
    /// Same volume as `directory`, so `commit` is an atomic move.
    public let tempDirectory: URL

    public init(directory: URL, tempDirectory: URL) {
        self.directory = directory
        self.tempDirectory = tempDirectory
    }

    // MARK: Listing

    /// Every recognised file under the folder, by relative path, sorted. Hidden entries, symlinks, files with an unknown
    /// extension or a bad name, and anything deeper than `AssetPath.maxDepth` levels are ignored.
    public func list() -> [ProjectAsset] { walk().files }

    /// Every folder under the folder, empty ones included, by relative path, sorted.
    public func folders() -> [String] { walk().folders }

    public func totalBytes() -> Int { list().reduce(0) { $0 + $1.bytes } }

    private func walk() -> (files: [ProjectAsset], folders: [String]) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: directory.path) else { return ([], []) }
        var files: [ProjectAsset] = []
        var folders: [String] = []
        while let relative = enumerator.nextObject() as? String {
            let parts = relative.split(separator: "/").map(String.init)
            let attributes = try? fm.attributesOfItem(atPath: directory.appendingPathComponent(relative).path)
            let itemType = attributes?[.type] as? FileAttributeType
            let isValid = parts.count <= AssetPath.maxDepth && parts.allSatisfy(AssetName.isPlainName)
            // `skipDescendants` is only safe on a directory; on a file it would skip its siblings too.
            if itemType == .typeDirectory, !isValid || parts.count == AssetPath.maxDepth { enumerator.skipDescendants() }
            guard isValid, let attributes else { continue }
            switch itemType {
            case .typeDirectory?:
                folders.append(relative)
            case .typeRegular?:
                if let kind = AssetKind(fileName: parts[parts.count - 1]), let size = attributes[.size] as? Int {
                    files.append(ProjectAsset(name: relative, bytes: size, kind: kind))
                }
            default:
                break
            }
        }
        return (files.sorted { $0.name < $1.name }, folders.sorted())
    }

    // MARK: Files

    public func write(name: String, data: Data) throws {
        let parts = try components(of: name)
        try prepareParents(of: parts, name: name)
        let url = fileURL(parts)
        if type(of: parts) == .typeDirectory { throw ProjectAssetError.alreadyExists(name) }
        try data.write(to: url, options: .atomic)
    }

    public func delete(name: String) throws {
        let parts = try components(of: name)
        try rejectSymlinks(in: parts, name: name)
        guard type(of: parts) == .typeRegular else { throw ProjectAssetError.notFound(name) }
        try FileManager.default.removeItem(at: fileURL(parts))
        pruneEmptyParents(of: parts)
    }

    /// The first `limit` bytes of the asset.
    public func read(name: String, limit: Int) throws -> Data {
        let parts = try components(of: name)
        try rejectSymlinks(in: parts, name: name)
        guard type(of: parts) == .typeRegular else { throw ProjectAssetError.notFound(name) }
        let handle = try FileHandle(forReadingFrom: fileURL(parts))
        defer { try? handle.close() }
        return try handle.read(upToCount: limit) ?? Data()
    }

    /// A fresh empty file under `.tmp/` for a streamed download to fill.
    public func makeTempFile() throws -> URL {
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let url = tempDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    /// Moves `temp` into the folder as `name`, creating its folders and replacing any existing asset of that name.
    public func commit(temp: URL, as name: String) throws {
        let parts = try components(of: name)
        try prepareParents(of: parts, name: name)
        let target = fileURL(parts)
        switch type(of: parts) {
        case .typeDirectory?: throw ProjectAssetError.alreadyExists(name)
        case nil: try FileManager.default.moveItem(at: temp, to: target)
        default: _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
        }
    }

    // MARK: Folders

    public func createFolder(_ path: String) throws {
        let parts = try components(of: path)
        try rejectSymlinks(in: parts, name: path)
        if let existing = type(of: parts), existing != .typeDirectory { throw ProjectAssetError.alreadyExists(path) }
        try FileManager.default.createDirectory(at: fileURL(parts), withIntermediateDirectories: true)
    }

    /// Deletes the folder and everything in it, then any parents left empty.
    public func deleteFolder(_ path: String) throws {
        let parts = try components(of: path)
        try rejectSymlinks(in: parts, name: path)
        guard type(of: parts) == .typeDirectory else { throw ProjectAssetError.notFound(path) }
        try FileManager.default.removeItem(at: fileURL(parts))
        pruneEmptyParents(of: parts)
    }

    /// Moves or renames a file or folder, creating the destination's folders. Refuses an existing destination (also one
    /// that differs only in case), a destination inside the item itself, and a folder move that would push its contents
    /// past `AssetPath.maxDepth` levels. A case-only rename of the item itself is allowed.
    public func move(from source: String, to destination: String) throws {
        let from = try components(of: source)
        let to = try components(of: destination)
        try rejectSymlinks(in: from, name: source)
        guard let sourceType = type(of: from) else { throw ProjectAssetError.notFound(source) }
        guard from != to else { return }
        let fromKey = from.joined(separator: "/").lowercased(), toKey = to.joined(separator: "/").lowercased()
        let isCaseOnlyRename = fromKey == toKey
        if !isCaseOnlyRename, toKey.hasPrefix(fromKey + "/") {
            throw ProjectAssetError.moveRejected("Can't move \"\(source)\" into itself.")
        }
        if sourceType == .typeDirectory {
            let deepest = to.count + subtreeDepth(of: from)
            guard deepest <= AssetPath.maxDepth else {
                throw ProjectAssetError.moveRejected("Moving \"\(source)\" to \"\(destination)\" would nest files more than \(AssetPath.maxDepth) levels deep.")
            }
        } else if AssetKind(fileName: to[to.count - 1]) == nil {
            throw ProjectAssetError.moveRejected("\"\(destination)\" needs an allowed file extension.")
        }
        try rejectSymlinks(in: Array(to.dropLast()), name: destination)
        try requireExactAncestors(of: to, name: destination)
        if !isCaseOnlyRename, siblingMatching(to[to.count - 1], inParent: Array(to.dropLast())) != nil {
            throw ProjectAssetError.alreadyExists(destination)
        }
        try FileManager.default.createDirectory(at: fileURL(Array(to.dropLast())), withIntermediateDirectories: true)
        if isCaseOnlyRename {
            // On a case-insensitive volume the two spellings are one entry, so hop through a temporary name.
            let hop = fileURL(Array(from.dropLast()) + [".move-\(UUID().uuidString)"])
            try FileManager.default.moveItem(at: fileURL(from), to: hop)
            try FileManager.default.moveItem(at: hop, to: fileURL(to))
        } else {
            try FileManager.default.moveItem(at: fileURL(from), to: fileURL(to))
        }
        pruneEmptyParents(of: from)
    }

    // MARK: Path safety

    private func components(of name: String) throws -> [String] {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...AssetPath.maxDepth).contains(parts.count), parts.allSatisfy(AssetName.isPlainName) else {
            throw ProjectAssetError.invalidPath(name)
        }
        return parts
    }

    private func fileURL(_ parts: [String]) -> URL {
        parts.reduce(directory) { $0.appendingPathComponent($1) }
    }

    /// The entry's type without following a symlink, or `nil` when nothing is there.
    private func type(of parts: [String]) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL(parts).path))?[.type] as? FileAttributeType
    }

    /// Throws if `parts`, or any folder on the way to it, is a symlink.
    private func rejectSymlinks(in parts: [String], name: String) throws {
        for end in parts.indices.map({ $0 + 1 }) {
            switch type(of: Array(parts[..<end])) {
            case nil: return
            case .typeSymbolicLink?: throw ProjectAssetError.symlinkInPath(name)
            default: continue
            }
        }
    }

    /// Creates the folders above `parts`, after checking that none is a symlink or a file.
    private func prepareParents(of parts: [String], name: String) throws {
        try rejectSymlinks(in: parts, name: name)
        let parents = Array(parts.dropLast())
        for end in parents.indices.map({ $0 + 1 }) {
            if let existing = type(of: Array(parents[..<end])), existing != .typeDirectory {
                throw ProjectAssetError.alreadyExists(parents[..<end].joined(separator: "/"))
            }
        }
        try FileManager.default.createDirectory(at: fileURL(parents), withIntermediateDirectories: true)
    }

    /// Every existing folder above the destination must be spelled exactly as it is on disk and be a folder.
    private func requireExactAncestors(of parts: [String], name: String) throws {
        for end in 0..<(parts.count - 1) {
            let parent = Array(parts[..<end])
            guard let existing = siblingMatching(parts[end], inParent: parent) else { continue }
            guard existing == parts[end] else {
                throw ProjectAssetError.moveRejected("\"\(name)\" spells \"\(parts[end])\" differently from the existing folder \"\(existing)\".")
            }
            if type(of: parent + [existing]) != .typeDirectory { throw ProjectAssetError.alreadyExists(name) }
        }
    }

    private func siblingMatching(_ name: String, inParent parent: [String]) -> String? {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: fileURL(parent).path)) ?? []
        return entries.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// How many levels the folder's deepest entry sits below it (0 for an empty folder), not counting the folder itself.
    private func subtreeDepth(of parts: [String]) -> Int {
        let enumerator = FileManager.default.enumerator(atPath: fileURL(parts).path)
        var deepest = 0
        while let relative = enumerator?.nextObject() as? String {
            deepest = max(deepest, relative.split(separator: "/").count)
        }
        return deepest
    }

    /// Removes folders left empty under `Assets/` by taking `parts` away, walking up and stopping at the first one in use.
    private func pruneEmptyParents(of parts: [String]) {
        var parents = Array(parts.dropLast())
        while !parents.isEmpty {
            let url = fileURL(parents)
            guard (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty == true else { return }
            try? FileManager.default.removeItem(at: url)
            parents.removeLast()
        }
    }

    /// A temp file untouched this long belongs to a download that died. It is far past the 60 s download timeout, so a
    /// live download (which keeps writing) is never swept.
    public static let staleTempAge: TimeInterval = 15 * 60

    /// Removes temp files left by downloads that never finished: those not modified in `staleTempAge`. A project load
    /// can happen while a background download is still writing, so fresh files stay.
    public func purgeTemp(now: Date = Date()) {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Self.staleTempAge)
        let files = (try? fm.contentsOfDirectory(at: tempDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            // An unreadable date is treated as stale: it can't be a download that is still writing.
            if modified.map({ $0 < cutoff }) ?? true { try? fm.removeItem(at: file) }
        }
    }
}
