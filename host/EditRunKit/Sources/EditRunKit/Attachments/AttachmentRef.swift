import Foundation

/// A file the user attached, by reference: threads and records keep this, never the bytes.
public struct AttachmentRef: Equatable, Sendable, Codable {
    public let name: String
    public let kind: AssetKind
    public let bytes: Int
    public init(name: String, kind: AssetKind, bytes: Int) {
        self.name = name; self.kind = kind; self.bytes = bytes
    }
}
