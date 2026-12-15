import Foundation

/// The files an import source produced, by `/`-separated path relative to the import root, sorted by path. Reads go
/// through an injected closure, so the mapper never touches the file system itself.
public struct ImportTree: Sendable {
    public struct File: Equatable, Sendable {
        public let path: String
        public let size: Int
        public init(path: String, size: Int) { self.path = path; self.size = size }
    }

    public let files: [File]
    private let reader: @Sendable (String) throws -> Data

    public init(files: [File], read: @escaping @Sendable (String) throws -> Data) {
        self.files = files.sorted { $0.path < $1.path }
        self.reader = read
    }

    public func read(_ path: String) throws -> Data { try reader(path) }

    public func contains(_ path: String) -> Bool { files.contains { $0.path == path } }

    /// A tree held in memory, for tests.
    public static func memory(_ contents: [String: Data]) -> ImportTree {
        ImportTree(files: contents.map { File(path: $0.key, size: $0.value.count) }) { path in
            guard let data = contents[path] else { throw CocoaError(.fileNoSuchFile) }
            return data
        }
    }

    /// Every regular file under `directory`. A symbolic link or any other non-regular file fails the scan; reads are
    /// limited to the scanned paths.
    public static func scan(directory: URL) throws(ImportError) -> ImportTree {
        let fm = FileManager.default
        let root = directory.standardizedFileURL
        guard let enumerator = fm.enumerator(atPath: root.path) else { throw .unreadable(root.lastPathComponent) }
        var files: [File] = []
        while let relative = enumerator.nextObject() as? String {
            guard let attributes = try? fm.attributesOfItem(atPath: root.appendingPathComponent(relative).path) else {
                throw .unreadable(relative)
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory: continue
            case .typeRegular: files.append(File(path: relative, size: (attributes[.size] as? NSNumber)?.intValue ?? 0))
            case .typeSymbolicLink: throw .symlink(relative)
            default: throw .unreadable(relative)
            }
        }
        let known = Set(files.map(\.path))
        return ImportTree(files: files) { path in
            guard known.contains(path) else { throw CocoaError(.fileNoSuchFile) }
            return try Data(contentsOf: root.appendingPathComponent(path))
        }
    }
}
