import Foundation
import CryptoKit

/// Content hashes used to spot files the user edited between agent requests. Keyed by name, so a change
/// of `fileOrder` alone is not a change.
public enum FileHashes {
    public struct Changes: Equatable, Sendable {
        public var added: [String]
        public var modified: [String]
        public var deleted: [String]
        public init(added: [String] = [], modified: [String] = [], deleted: [String] = []) {
            self.added = added; self.modified = modified; self.deleted = deleted
        }
        public static let none = Changes()
        public var isEmpty: Bool { added.isEmpty && modified.isEmpty && deleted.isEmpty }
    }

    /// Hex SHA-256 of each file's UTF-8 contents.
    public static func compute(_ contents: [String: String]) -> [String: String] {
        contents.mapValues { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    /// With no baseline there is nothing to compare against, so nothing counts as changed.
    public static func changes(baseline: [String: String]?, current: [String: String]) -> Changes {
        guard let baseline else { return .none }
        return Changes(added: current.keys.filter { baseline[$0] == nil }.sorted(),
                       modified: current.keys.filter { baseline[$0] != nil && baseline[$0] != current[$0] }.sorted(),
                       deleted: baseline.keys.filter { current[$0] == nil }.sorted())
    }
}
