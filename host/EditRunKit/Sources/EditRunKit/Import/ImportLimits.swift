import Foundation

/// Bounds on an imported archive. The extracted cap is enforced on the bytes actually inflated, not on the sizes an
/// archive declares.
public struct ImportLimits: Equatable, Sendable {
    public let maxCompressedBytes: Int
    public let maxEntries: Int
    public let maxExtractedBytes: Int

    public init(maxCompressedBytes: Int, maxEntries: Int, maxExtractedBytes: Int) {
        self.maxCompressedBytes = maxCompressedBytes
        self.maxEntries = maxEntries
        self.maxExtractedBytes = maxExtractedBytes
    }

    public static let standard = ImportLimits(maxCompressedBytes: 25 << 20, maxEntries: 10_000, maxExtractedBytes: 150 << 20)
}
