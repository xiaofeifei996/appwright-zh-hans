import Foundation

public enum ProjectZipError: Error, Equatable, LocalizedError {
    case notAZip
    case archiveTooLarge
    case tooManyEntries
    /// The running total of inflated bytes passed the cap while writing this entry.
    case extractedTooLarge(String)
    /// Absolute, `..`, `.`, empty, backslash or NUL path components.
    case unsafePath(String)
    case symlink(String)
    case encrypted(String)
    /// Two entries share a path (ignoring case), or a file and a folder do.
    case duplicateEntry(String)
    case unsupported(String)
    case corrupt(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAZip: "The file isn't a zip archive."
        case .archiveTooLarge: "The zip is too large to import (25 MB at most)."
        case .tooManyEntries: "The zip has too many files to import (10,000 at most)."
        case .extractedTooLarge(let n): "The zip expands to more than 150 MB (stopped at “\(n)”)."
        case .unsafePath(let n): "The zip contains an unsafe path: “\(n)”."
        case .symlink(let n): "The zip contains a symbolic link: “\(n)”."
        case .encrypted(let n): "The zip contains an encrypted file: “\(n)”."
        case .duplicateEntry(let n): "The zip contains “\(n)” more than once."
        case .unsupported(let what): "The zip uses a feature Appwright can't read (\(what))."
        case .corrupt(let n): "The zip is damaged at “\(n)”."
        case .writeFailed(let reason): "The zip couldn't be unpacked: \(reason)"
        }
    }
}

/// Unpacks a project zip into a fresh directory, all or nothing. Every entry name is checked before anything is
/// written, and Finder's metadata (`__MACOSX/`, `._*`, `.DS_Store`) is dropped.
public enum ProjectZipExtractor {
    /// Longest entry name and deepest path accepted; checked before any per-path work.
    public static let maxPathBytes = 1024
    public static let maxPathComponents = 64

    /// Extracts to a hidden temp folder beside `destination`, then renames it into place. `destination` must not
    /// exist. A failure removes the temp folder and leaves nothing at `destination`.
    public static func extract(zip: URL, to destination: URL, limits: ImportLimits = .standard) throws(ProjectZipError) {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: zip.path))?[.size] as? NSNumber else { throw .notAZip }
        guard size.intValue <= limits.maxCompressedBytes else { throw .archiveTooLarge }
        let reader: ZipReader
        do {
            reader = try ZipReader(url: zip, limits: .init(maxEntries: limits.maxEntries, maxDirectoryBytes: limits.maxCompressedBytes))
        } catch {
            throw map(error, entry: zip.lastPathComponent)
        }
        let planned = try plan(reader.entries)
        guard !fm.fileExists(atPath: destination.path) else { throw .writeFailed("the destination already exists") }
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            try write(planned, from: reader, into: temp, limits: limits)
            try fm.moveItem(at: temp, to: destination)
        } catch {
            try? fm.removeItem(at: temp)
            throw map(error, entry: zip.lastPathComponent)
        }
    }

    private struct Planned {
        let entry: ZipReader.Entry
        let components: [String]
    }

    /// Validates every entry and returns the ones to write, in archive order.
    private static func plan(_ entries: [ZipReader.Entry]) throws(ProjectZipError) -> [Planned] {
        var files = Set<String>(), folders = Set<String>()
        var planned: [Planned] = []
        for entry in entries {
            let components = try components(of: entry.name)
            if isMetadata(components) { continue }
            if entry.isSymlink { throw .symlink(entry.name) }
            let keys = components.indices.map { key(components[...$0]) }
            // No parent may already be a file.
            if keys.dropLast().contains(where: files.contains) { throw .duplicateEntry(entry.name) }
            let own = keys[keys.count - 1]
            if entry.isDirectory {
                if files.contains(own) { throw .duplicateEntry(entry.name) }
            } else {
                if files.contains(own) || folders.contains(own) { throw .duplicateEntry(entry.name) }
                files.insert(own)
            }
            folders.formUnion(entry.isDirectory ? keys : keys.dropLast())
            planned.append(Planned(entry: entry, components: components))
        }
        return planned
    }

    /// The path's components; refuses anything that could resolve outside the destination.
    private static func components(of name: String) throws(ProjectZipError) -> [String] {
        guard name.utf8.count <= maxPathBytes else { throw .unsafePath(name) }
        let trimmed = name.hasSuffix("/") ? String(name.dropLast()) : name
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !trimmed.isEmpty, !name.contains("\0"), !name.contains("\\"),
              parts.count <= maxPathComponents,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw .unsafePath(name) }
        return parts
    }

    private static func isMetadata(_ components: [String]) -> Bool {
        guard let last = components.last else { return false }
        return components[0] == "__MACOSX" || last == ".DS_Store" || last.hasPrefix("._")
    }

    /// Case- and normalization-insensitive, as APFS compares names.
    private static func key(_ components: ArraySlice<String>) -> String {
        ImportNames.collisionKey(components.joined(separator: "/"))
    }

    private static func write(_ planned: [Planned], from reader: ZipReader, into root: URL, limits: ImportLimits) throws {
        let fm = FileManager.default
        var total = 0
        for item in planned {
            let url = item.components.reduce(root) { $0.appendingPathComponent($1) }
            if item.entry.isDirectory {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // O_EXCL: a name the checks above missed must never overwrite a file already written.
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard descriptor >= 0 else {
                throw errno == EEXIST ? ProjectZipError.duplicateEntry(item.entry.name) : ProjectZipError.writeFailed(item.entry.name)
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var overCap = false
            do {
                try reader.read(item.entry) { bytes in
                    total += bytes.count
                    guard total <= limits.maxExtractedBytes else { overCap = true; throw ProjectZipError.extractedTooLarge(item.entry.name) }
                    try handle.write(contentsOf: Data(bytes))
                }
            } catch {
                if overCap { throw ProjectZipError.extractedTooLarge(item.entry.name) }
                throw map(error, entry: item.entry.name)
            }
        }
    }

    private static func map(_ error: Error, entry: String) -> ProjectZipError {
        switch error {
        case let error as ProjectZipError: return error
        case let failure as ZipReader.Failure:
            switch failure {
            case .notAZip: return .notAZip
            case .tooLarge: return .tooManyEntries
            case .encrypted(let name): return .encrypted(name)
            case .unsupported(let what): return .unsupported(what)
            case .corrupt(let name): return .corrupt(name)
            }
        case is CocoaError: return .writeFailed(error.localizedDescription)
        default: return .corrupt(entry)
        }
    }
}
