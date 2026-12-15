import Testing
import Foundation
@testable import EditRunKit

@Suite struct P12FileReaderTests {
    func scratchFile(_ bytes: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).p12")
        try bytes.write(to: url)
        return url
    }

    @Test func readsTheFileContents() async throws {
        let url = try scratchFile(Data("pfx-bytes".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await P12FileReader.read(url) == Data("pfx-bytes".utf8))
    }

    @Test func aFileOverTheLimitIsRejectedBeforeItIsFullyLoaded() async throws {
        let url = try scratchFile(Data(repeating: 1, count: 11))
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: CertificateImportRejection.fileTooLarge) { try await P12FileReader.read(url, limit: 10) }
    }

    @Test func aFileExactlyAtTheLimitIsRead() async throws {
        let url = try scratchFile(Data(repeating: 1, count: 10))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await P12FileReader.read(url, limit: 10).count == 10)
    }

    @Test func aMissingFileThrowsInsteadOfReturningEmptyData() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).p12")
        await #expect(throws: (any Error).self) { try await P12FileReader.read(url) }
    }
}
