import Foundation

/// Reads one file from a folder a guest app can write to, without letting the guest steer the read. The guest
/// owns everything below its container, so every component below the trusted `root` could be a symlink to
/// somewhere else, and the file itself could be a FIFO or device. Each component is opened with `O_NOFOLLOW`
/// relative to the one before it, and the file must be a regular one, so nothing outside `root` is reachable and
/// nothing blocks.
public enum ConfinedFile {
    /// The bytes of `root/<path…>`, or nil when any component is a symlink, the file isn't regular, is empty,
    /// is longer than `maxBytes`, or can't be read. `root` itself is trusted (host-owned) and may be reached through links.
    public static func read(under root: URL, path: [String], maxBytes: Int) -> Data? {
        guard maxBytes > 0, let opened = openRegular(under: root, path: path) else { return nil }
        defer { close(opened.descriptor) }
        guard opened.size > 0, opened.size <= off_t(maxBytes) else { return nil }
        return readAll(opened.descriptor, expected: Int(opened.size), limit: maxBytes)
    }

    /// Exactly the first `count` bytes of the file, under the same rules as `read` but with no limit on the file's
    /// length: a header peek at a large executable. Nil when the file is shorter than `count`.
    public static func readPrefix(under root: URL, path: [String], count: Int) -> Data? {
        guard count > 0, let opened = openRegular(under: root, path: path) else { return nil }
        defer { close(opened.descriptor) }
        guard opened.size >= off_t(count) else { return nil }
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let got = buffer.withUnsafeMutableBytes { Darwin.read(opened.descriptor, $0.baseAddress! + filled, count - filled) }
            if got <= 0 { return nil }
            filled += got
        }
        return Data(buffer)
    }

    /// The opened regular file (caller closes) and its size at open time.
    private static func openRegular(under root: URL, path: [String]) -> (descriptor: Int32, size: off_t)? {
        guard let name = path.last, path.allSatisfy(isPlainComponent) else { return nil }
        var directory = open(root.path, O_RDONLY | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for component in path.dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        // O_NONBLOCK: opening a FIFO with no writer must return at once so the S_ISREG check can refuse it.
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return nil }
        var info = stat()
        guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { close(file); return nil }
        return (file, info.st_size)
    }

    /// Creates an empty regular file `root/<path…>` that must not exist yet, opening each directory on the way with
    /// `O_NOFOLLOW`, so a link the guest planted can't send the write elsewhere. True when it was created.
    public static func createEmpty(under root: URL, path: [String]) -> Bool {
        create(under: root, path: path, contents: Data())
    }

    /// Like `createEmpty`, with `contents` written into the new file. A file left part-written is removed.
    public static func create(under root: URL, path: [String], contents: Data) -> Bool {
        guard let name = path.last, path.allSatisfy(isPlainComponent), let directory = openParent(under: root, path: path) else {
            return false
        }
        defer { close(directory) }
        return writeNew(in: directory, name: name, contents: contents)
    }

    /// Like `create`, but a reader scanning the folder sees the file whole or not at all: the contents go to a hidden
    /// temporary name first, which is then renamed into place without replacing anything (`RENAME_EXCL`). An
    /// existing file or link at the name refuses it, and the temporary file is removed on any failure.
    public static func createAtomically(under root: URL, path: [String], contents: Data) -> Bool {
        guard let name = path.last, path.allSatisfy(isPlainComponent), let directory = openParent(under: root, path: path) else {
            return false
        }
        defer { close(directory) }
        let temporary = ".\(name).\(UUID().uuidString).tmp"
        guard writeNew(in: directory, name: temporary, contents: contents) else { return false }
        guard renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            unlinkat(directory, temporary, 0)
            return false
        }
        return true
    }

    /// One name in a folder, and whether it is a regular file (not a link, folder, FIFO or device).
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let isRegular: Bool
    }

    /// The entries of the folder `root/<path…>` (without `.` and `..`), every folder on the way opened with
    /// `O_NOFOLLOW`; nil when any of them is a link or can't be opened.
    public static func entries(under root: URL, path: [String]) -> [Entry]? {
        guard path.allSatisfy(isPlainComponent), let parent = openParent(under: root, path: path + ["."]) else { return nil }
        guard let stream = fdopendir(parent) else { close(parent); return nil }
        defer { closedir(stream) }
        var result: [Entry] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            guard name != ".", name != ".." else { continue }
            var isRegular = Int32(entry.pointee.d_type) == DT_REG
            if Int32(entry.pointee.d_type) == DT_UNKNOWN {
                var info = stat()
                isRegular = fstatat(dirfd(stream), name, &info, AT_SYMLINK_NOFOLLOW) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            }
            result.append(Entry(name: name, isRegular: isRegular))
        }
        return result
    }

    /// The directory holding `path`'s last component, each step opened with `O_NOFOLLOW`; the caller closes it.
    private static func openParent(under root: URL, path: [String]) -> Int32? {
        var directory = open(root.path, O_RDONLY | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        for component in path.dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            close(directory)
            guard next >= 0 else { return nil }
            directory = next
        }
        return directory
    }

    /// Creates `name` in `directory` (never an existing file or link) and writes `contents`; removes it if part-written.
    private static func writeNew(in directory: Int32, name: String, contents: Data) -> Bool {
        let file = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        var written = 0
        while written < contents.count {
            let count = contents.withUnsafeBytes { Darwin.write(file, $0.baseAddress! + written, contents.count - written) }
            guard count > 0 else { unlinkat(directory, name, 0); return false }
            written += count
        }
        return true
    }

    /// Removes `root/<path…>` only if it is a regular file, opening each directory on the way with `O_NOFOLLOW` and
    /// unlinking relative to the last one. Never recurses and never removes a directory, link or other type: a guest
    /// that plants one under a name we expect leaves it as it is. True when a file was removed.
    public static func removeRegular(under root: URL, path: [String]) -> Bool {
        guard let name = path.last, path.allSatisfy(isPlainComponent) else { return false }
        var directory = open(root.path, O_RDONLY | O_DIRECTORY)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        for component in path.dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard next >= 0 else { return false }
            close(directory)
            directory = next
        }
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return unlinkat(directory, name, 0) == 0
    }

    private static func isPlainComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Reads to the end, but never more than `limit` bytes, however the file changes while it is read.
    private static func readAll(_ file: Int32, expected: Int, limit: Int) -> Data? {
        var data = Data(capacity: expected)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
            if count < 0 { return nil }
            if count == 0 { return data.isEmpty ? nil : data }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit { return nil }
        }
    }
}
