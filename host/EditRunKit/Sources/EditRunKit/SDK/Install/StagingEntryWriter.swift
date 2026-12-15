import CryptoKit
import Foundation

enum StagingError: Error, Equatable {
    case checksumMismatch(String)
    case pathOutsideRoot(String)
    case transformFailed(String)
    case io(String)
}

/// Writes extracted SDK files under a staging root. Each file streams to `<path>.part` while
/// it is hashed; it is renamed into place only if the hash matches the index, then reported
/// through `onCommitted`. Dirs and symlinks come from the index, never from the archive, and
/// every path is checked to resolve inside the root.
final class StagingEntryWriter: EntrySink, @unchecked Sendable {
    /// .tbd files are buffered whole for the transform; they are a few hundred KB at most.
    static let maxTransformBytes = 16 << 20

    let root: URL
    private let fileManager: FileManager
    private let onCommitted: @Sendable (SDKIndex.Entry) -> Void

    init(root: URL, fileManager: FileManager = .default,
         onCommitted: @escaping @Sendable (SDKIndex.Entry) -> Void = { _ in }) throws {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root.resolvingSymlinksInPath()
        self.fileManager = fileManager
        self.onCommitted = onCommitted
    }

    func open(_ entry: SDKIndex.Entry) throws -> EntryOutput {
        let dest = try containedURL(entry.path)
        return try StagingFileOutput(entry: entry, dest: dest, onCommitted: onCommitted)
    }

    /// Creates the index's dirs and symlinks; safe to repeat.
    func createDirectoriesAndSymlinks(_ entries: [SDKIndex.Entry]) throws {
        for entry in entries where entry.kind == .dir {
            let dest = try containedURL(entry.path)
            try fileManager.createDirectory(at: dest, withIntermediateDirectories: true)
        }
        for entry in entries where entry.kind == .symlink {
            guard let target = entry.target else { continue }
            let dest = try containedURL(entry.path)
            if (try? fileManager.attributesOfItem(atPath: dest.path)) != nil { try fileManager.removeItem(at: dest) }
            try fileManager.createSymbolicLink(atPath: dest.path, withDestinationPath: target)
        }
    }

    /// `root/path`, with its parent created and resolved through any symlinks; throws if the
    /// lexical path or the resolved parent leaves the root.
    private func containedURL(_ path: String) throws -> URL {
        let lexical = root.appendingPathComponent(path).standardizedFileURL
        guard isInside(lexical.path), !path.isEmpty else { throw StagingError.pathOutsideRoot(path) }
        let parent = lexical.deletingLastPathComponent()
        guard isInside(deepestExistingAncestor(of: parent).resolvingSymlinksInPath().path, orRoot: true) else {
            throw StagingError.pathOutsideRoot(path)
        }
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let realParent = parent.resolvingSymlinksInPath()
        guard isInside(realParent.path, orRoot: true) else { throw StagingError.pathOutsideRoot(path) }
        return realParent.appendingPathComponent(lexical.lastPathComponent)
    }

    private func deepestExistingAncestor(of url: URL) -> URL {
        var current = url
        while !fileManager.fileExists(atPath: current.path), current.path != "/" { current.deleteLastPathComponent() }
        return current
    }

    private func isInside(_ path: String, orRoot: Bool = false) -> Bool {
        path.hasPrefix(root.path + "/") || (orRoot && path == root.path)
    }
}

/// One staged file: `<dest>.part`, hashed as it is written (after the transform, if any).
final class StagingFileOutput: EntryOutput {
    private let entry: SDKIndex.Entry
    private let dest: URL
    private let part: URL
    private let onCommitted: @Sendable (SDKIndex.Entry) -> Void
    private var fd: Int32
    private var hasher = SHA256()
    private var buffer: Data?

    init(entry: SDKIndex.Entry, dest: URL, onCommitted: @escaping @Sendable (SDKIndex.Entry) -> Void) throws {
        self.entry = entry
        self.dest = dest
        part = URL(fileURLWithPath: dest.path + ".part")
        self.onCommitted = onCommitted
        fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw StagingError.io(entry.path) }
        buffer = entry.transform == nil ? nil : Data(capacity: min(entry.size ?? 0, StagingEntryWriter.maxTransformBytes))
    }

    deinit { if fd >= 0 { Darwin.close(fd) } }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        if buffer != nil {
            buffer!.append(contentsOf: bytes)
            guard buffer!.count <= StagingEntryWriter.maxTransformBytes else { throw StagingError.transformFailed(entry.path) }
        } else {
            try writeOut(bytes)
        }
    }

    func close() throws {
        if let raw = buffer {
            buffer = nil
            guard let fixed = TBDTransform.addArm64Targets(raw) else { discard(); throw StagingError.transformFailed(entry.path) }
            try fixed.withUnsafeBytes { try writeOut($0) }
        }
        let closed = Darwin.close(fd)
        fd = -1
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard closed == 0 else { discard(); throw StagingError.io(entry.path) }
        guard digest == entry.sha256 else { discard(); throw StagingError.checksumMismatch(entry.path) }
        guard chmod(part.path, mode_t((entry.mode ?? 0o644) & 0o755)) == 0, rename(part.path, dest.path) == 0 else {
            discard(); throw StagingError.io(entry.path)
        }
        onCommitted(entry)
    }

    func discard() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
        unlink(part.path)
    }

    private func writeOut(_ bytes: UnsafeRawBufferPointer) throws {
        hasher.update(bufferPointer: bytes)
        var rest = bytes[...]
        while !rest.isEmpty {
            let n = Darwin.write(fd, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
            guard n > 0 else { discard(); throw StagingError.io(entry.path) }
            rest = rest.dropFirst(n)
        }
    }
}
