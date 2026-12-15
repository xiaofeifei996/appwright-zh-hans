import Foundation

/// One row of the Assets sheet: a folder with its children, or a file.
public enum AssetNode: Equatable, Sendable, Identifiable {
    case folder(path: String, children: [AssetNode])
    case file(ProjectAsset)

    public var id: String {
        switch self {
        case .folder(let path, _): "d:\(path)"
        case .file(let asset): "f:\(asset.name)"
        }
    }

    /// The full relative path.
    public var path: String {
        switch self {
        case .folder(let path, _): path
        case .file(let asset): asset.name
        }
    }

    /// The last path component, what a row shows.
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    /// Files in the node and below it.
    public var fileCount: Int {
        switch self {
        case .file: 1
        case .folder(_, let children): children.reduce(0) { $0 + $1.fileCount }
        }
    }
}

/// Folder structure for the Assets sheet and its Move to… picker. Pure, so the ordering and the move rules are tested here.
public enum AssetTree {
    /// Folders first, then files, each group in natural order (`frame2` before `frame10`, case ignored). A folder a file's
    /// path implies shows even when it isn't in `folders`.
    public static func build(files: [ProjectAsset], folders: [String]) -> [AssetNode] {
        var allFolders = Set(folders)
        for file in files {
            let parts = file.name.split(separator: "/").map(String.init)
            for end in 1..<max(parts.count, 1) { allFolders.insert(parts[..<end].joined(separator: "/")) }
        }
        func children(of parent: String?) -> [AssetNode] {
            let folderNodes = allFolders.filter { parentPath(of: $0) == parent }
                .sorted { natural(lastComponent($0), lastComponent($1)) }
                .map { AssetNode.folder(path: $0, children: children(of: $0)) }
            let fileNodes = files.filter { parentPath(of: $0.name) == parent }
                .sorted { natural(lastComponent($0.name), lastComponent($1.name)) }
                .map(AssetNode.file)
            return folderNodes + fileNodes
        }
        return children(of: nil)
    }

    /// Folders the item at `path` (a file or a folder) can move into, excluding the root: not itself, not inside itself, not
    /// where it already is, and not where its deepest entry would pass `AssetPath.maxDepth` levels. Sorted by path.
    public static func moveDestinations(for path: String, files: [ProjectAsset], folders: [String]) -> [String] {
        let isFolder = folders.contains(path) || files.contains { $0.name.hasPrefix(path + "/") }
        let height = isFolder ? 1 + subtreeDepth(of: path, files: files, folders: folders) : 1
        let current = parentPath(of: path)
        var candidates = Set(folders)
        for file in files {
            let parts = file.name.split(separator: "/").map(String.init)
            for end in 1..<max(parts.count, 1) { candidates.insert(parts[..<end].joined(separator: "/")) }
        }
        return candidates.filter { target in
            guard target != current else { return false }
            if isFolder, target == path || target.hasPrefix(path + "/") { return false }
            return target.split(separator: "/").count + height <= AssetPath.maxDepth
        }.sorted { pathPrecedes($0, $1) }
    }

    /// Whether the root is a destination: only for an item that isn't there already.
    public static func canMoveToRoot(_ path: String) -> Bool { path.contains("/") }

    // MARK: Helpers

    private static func subtreeDepth(of folder: String, files: [ProjectAsset], folders: [String]) -> Int {
        let below = folders.filter { $0.hasPrefix(folder + "/") } + files.map(\.name).filter { $0.hasPrefix(folder + "/") }
        let base = folder.split(separator: "/").count
        return below.map { $0.split(separator: "/").count - base }.max() ?? 0
    }

    /// The folder a path is in, or nil at the top level.
    public static func parentPath(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }

    /// The last component of a path.
    public static func lastComponent(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// Parents before their children, siblings in natural order: the order a tree lists them in.
    private static func pathPrecedes(_ a: String, _ b: String) -> Bool {
        let left = a.split(separator: "/").map(String.init), right = b.split(separator: "/").map(String.init)
        for (x, y) in zip(left, right) where x != y { return natural(x, y) }
        return left.count < right.count
    }

    private static func natural(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
}
