import CryptoKit
import Foundation

public protocol SDKIndexSource: Sendable {
    func bytes() async throws -> Data
}

/// Loads the pinned index: the bundled copy first, then the remote one; the hash is checked
/// before anything is decoded.
public struct SDKIndexLoader: Sendable {
    public let bundled: any SDKIndexSource
    public let remote: (any SDKIndexSource)?
    public let pin: SDKCatalog.Pin

    public init(bundled: any SDKIndexSource, remote: (any SDKIndexSource)?, pin: SDKCatalog.Pin) {
        self.bundled = bundled; self.remote = remote; self.pin = pin
    }

    public func load() async throws -> SDKIndex {
        do {
            return try await verified(bundled)
        } catch {
            guard let remote else { throw error }
            return try await verified(remote)
        }
    }

    private func verified(_ source: any SDKIndexSource) async throws -> SDKIndex {
        let data = try await source.bytes()
        guard MachOHash.sha256Hex(of: data) == pin.indexSHA256 else { throw SDKIndexError.hashMismatch }
        let index = try SDKIndex.decode(data)
        guard index.sdkName == pin.sdkName, index.sdkVersion == pin.sdkVersion else { throw SDKIndexError.malformed }
        return index
    }
}

/// An index file on disk, such as the copy bundled with the app.
public struct FileIndexSource: SDKIndexSource {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func bytes() async throws -> Data { try Data(contentsOf: url) }
}
