import Foundation

public enum BundleZipError: Error, Equatable {
    case notFound
    /// A symlink at the root or inside the tree. Carries the bundle-relative path (or the root's name).
    case symlink(String)
    /// A regular file with more than one hard link: it could be another folder's file linked into the bundle.
    case hardLink(String)
    /// Anything that is not a plain file or folder (FIFO, socket, device).
    case unsupported(String)
    /// A file over the per-file limit, or `"<total>"` when the whole bundle is over the total limit.
    case tooLarge(String)
    case unreadable(String)
}

/// Turns an `.app` folder into zip entries under a prefix such as `Payload/X.app`. The order is sorted and depth-first
/// (a folder before its contents) so the archive is deterministic. Every node is examined with `lstat`, never followed:
/// only plain folders and single-link regular files within the size limits are allowed. A symlink, a hard link to a
/// file somewhere else, or a FIFO would otherwise pull foreign bytes into the archive or hang the reader.
public enum BundleZipEntries {
    public static func entries(of root: URL, under prefix: String, limits: ZipLimits = .export) throws -> [ZipWriter.Entry] {
        guard try node(at: root, label: root.lastPathComponent) == .directory(root) else {
            throw BundleZipError.unreadable(root.lastPathComponent)
        }
        var entries = [ZipWriter.Entry.directory(prefix)]
        var total = 0
        try walk(root, relative: "", prefix: prefix, limits: limits, total: &total, into: &entries)
        return entries
    }

    /// The same entries with the leading `old` path component replaced by `new`.
    public static func rebase(_ entries: [ZipWriter.Entry], from old: String, to new: String) -> [ZipWriter.Entry] {
        entries.map { entry in
            guard entry.path == old + "/" || entry.path.hasPrefix(old + "/") else { return entry }
            return ZipWriter.Entry(path: new + entry.path.dropFirst(old.count), source: entry.source, mode: entry.mode)
        }
    }

    private enum Node: Equatable {
        case directory(URL)
        case file(size: Int, executable: Bool)
    }

    private static func node(at url: URL, label: String) throws -> Node {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? BundleZipError.notFound : BundleZipError.unreadable(label)
        }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: throw BundleZipError.symlink(label)
        case S_IFDIR: return .directory(url)
        case S_IFREG:
            guard info.st_nlink == 1 else { throw BundleZipError.hardLink(label) }
            return .file(size: Int(info.st_size), executable: info.st_mode & 0o100 != 0)
        default: throw BundleZipError.unsupported(label)
        }
    }

    private static func walk(_ dir: URL, relative: String, prefix: String, limits: ZipLimits, total: inout Int,
                             into entries: inout [ZipWriter.Entry]) throws {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
        catch { throw BundleZipError.unreadable(relative.isEmpty ? dir.lastPathComponent : relative) }
        for name in names {
            let childRelative = relative.isEmpty ? name : relative + "/" + name
            let url = dir.appendingPathComponent(name)
            let path = prefix + "/" + childRelative
            switch try node(at: url, label: childRelative) {
            case .directory:
                entries.append(.directory(path))
                try walk(url, relative: childRelative, prefix: prefix, limits: limits, total: &total, into: &entries)
            case .file(let size, let executable):
                guard size <= limits.maxFileBytes else { throw BundleZipError.tooLarge(childRelative) }
                total += size
                guard total <= limits.maxTotalBytes else { throw BundleZipError.tooLarge("<total>") }
                entries.append(.file(path, url: url, executable: executable))
            }
        }
    }
}
