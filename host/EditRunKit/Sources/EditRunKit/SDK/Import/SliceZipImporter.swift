import Foundation

/// Installs the index's files from a slice zip (`make-sdk-slice.py --zip`). Only index paths
/// are written, through the same staging writer as the download, so every file is hashed and
/// contained. Dirs and symlinks come from the index; anything else in the zip is reported and
/// skipped. The writer re-applies the .tbd fix, which leaves already-fixed text unchanged.
struct SliceZipImporter {
    enum Failure: Error, Equatable {
        case missingFile(String)
        case duplicateEntry(String)
        /// An entry declares more bytes than its index file can have.
        case oversized(String)
    }

    let index: SDKIndex

    /// Writes every index file; returns the zip entries that were skipped.
    func run(_ zip: ZipReader, into sink: EntrySink, progress: (Int) -> Void) throws -> [String] {
        var byName: [String: ZipReader.Entry] = [:]
        for entry in zip.entries where !entry.isDirectory {
            guard byName.updateValue(entry, forKey: entry.name) == nil else { throw Failure.duplicateEntry(entry.name) }
        }
        let files = index.files
        let wanted = Set(files.map(\.path))
        for file in files where byName[file.path].map({ $0.isSymlink }) ?? true { throw Failure.missingFile(file.path) }
        for file in files {
            guard byName[file.path]!.size <= Self.maxBytes(of: file) else { throw Failure.oversized(file.path) }
            let output = try sink.open(file)
            do {
                try zip.read(byName[file.path]!) { try output.write($0) }
                try output.close()
            } catch {
                output.discard()
                throw error
            }
            progress(file.size ?? 0)
        }
        return byName.keys.filter { !wanted.contains($0) || byName[$0]!.isSymlink }.sorted()
    }

    /// The most bytes a zip entry may hold for `file`: its archive size, plus room for the .tbd
    /// rewrite (which doesn't grow Apple's files, so the margin is only a safety allowance). The
    /// reader stops any entry that produces more than it declares.
    static func maxBytes(of file: SDKIndex.Entry) -> Int {
        let size = file.size ?? 0
        return file.transform == nil ? size : size + size / 4 + tbdMargin
    }

    private static let tbdMargin = 4096
}

/// What the import skipped: zip entries that aren't SDK files.
public struct SliceImportReport: Equatable, Sendable {
    public let ignored: [String]
}

/// Why an import failed, in user terms.
public enum SDKImportError: Error, Equatable, Sendable {
    /// Not a zip this app can read (damaged, encrypted, ZIP64 or another format).
    case notASliceZip
    case missingFile(String)
    /// A file differs from the pinned SDK: the zip came from another Xcode version.
    case checksumMismatch(String)
    case insufficientStorage(needed: Int, available: Int)
    /// The zip is for an SDK version this Appwright doesn't list.
    case unsupportedVersion(String)
    case indexUnavailable
    case writeFailed
}
