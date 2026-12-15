import Foundation

protocol FreeSpaceProvider: Sendable {
    func availableBytes(at url: URL) throws -> Int
}

/// Free space as iOS reports it for user-initiated, important downloads.
struct VolumeFreeSpace: FreeSpaceProvider {
    func availableBytes(at url: URL) throws -> Int {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
        let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Int(values.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

enum StorageCheck {
    /// The download needs about 1.5× its size free while it runs.
    static func ensureSpace(forDownload bytes: Int, at url: URL, provider: any FreeSpaceProvider) throws {
        try ensureSpace(bytes * 3 / 2, at: url, provider: provider)
    }

    static func ensureSpace(_ needed: Int, at url: URL, provider: any FreeSpaceProvider) throws {
        let available = try provider.availableBytes(at: url)
        guard available >= needed else { throw SDKDownloadError.insufficientStorage(needed: needed, available: available) }
    }
}
