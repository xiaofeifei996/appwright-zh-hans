import Foundation

/// The file operations the SDK staging area needs, injectable so tests can fail them.
protocol SDKFileSystem: Sendable {
    func fileExists(_ url: URL) -> Bool
    func createDirectory(_ url: URL) throws
    func removeItem(_ url: URL) throws
    func moveItem(_ from: URL, to: URL) throws
    /// Atomically exchanges two existing paths.
    func swapItems(_ a: URL, _ b: URL) throws
    /// Writes atomically (temp file, then rename).
    func write(_ data: Data, to url: URL) throws
    func read(_ url: URL) throws -> Data
    func contentsOfDirectory(_ url: URL) throws -> [URL]
}

struct LocalFileSystem: SDKFileSystem {
    private var fm: FileManager { .default }

    func fileExists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    func createDirectory(_ url: URL) throws { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    func removeItem(_ url: URL) throws { if fileExists(url) { try fm.removeItem(at: url) } }
    func moveItem(_ from: URL, to: URL) throws { try fm.moveItem(at: from, to: to) }

    func swapItems(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
        }
    }

    func write(_ data: Data, to url: URL) throws { try data.write(to: url, options: .atomic) }
    func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }
    func contentsOfDirectory(_ url: URL) throws -> [URL] {
        guard fileExists(url) else { return [] }
        return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }
}
