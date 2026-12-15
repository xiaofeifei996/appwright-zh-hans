import Foundation

/// Reads a user-picked p12 for import. The read is file-coordinated, so an iCloud placeholder downloads first
/// instead of reading as missing. The size cap applies before the bytes are loaded, so a huge file can't
/// exhaust memory, and the security-scoped access ends as soon as the read does.
public enum P12FileReader {
    public static func read(_ url: URL, limit: Int = CertificateImportCoordinator.maxFileSize) async throws -> Data {
        // Coordination blocks while a download finishes, so it never runs on the main actor.
        try await Task.detached { try readCoordinated(url, limit: limit) }.value
    }

    private static func readCoordinated(_ url: URL, limit: Int) throws -> Data {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result { try readCapped(readable, limit: limit) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func readCapped(_ url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw CertificateImportRejection.fileTooLarge }
        return data
    }
}
