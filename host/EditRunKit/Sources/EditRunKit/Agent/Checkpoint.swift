import Foundation

/// Why a checkpoint was taken: before an agent request, by the user, or automatically before a restore.
public enum CheckpointKind: String, Codable, CaseIterable, Sendable {
    case agent, manual, beforeRestore
}

/// `meta.json` inside a checkpoint.
public struct CheckpointMeta: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: CheckpointKind
    /// The request's prompt excerpt, a name the user typed, or "Before restoring '…'". At most `Checkpoint.maxLabel` characters.
    public let label: String
    public init(date: Date, kind: CheckpointKind, label: String) { self.date = date; self.kind = kind; self.label = label }
}

public struct Checkpoint: Equatable, Identifiable, Sendable {
    public static let maxLabel = 60
    public let id: Int
    public let meta: CheckpointMeta
    public init(id: Int, meta: CheckpointMeta) { self.id = id; self.meta = meta }

    /// The label, or a plain name for a checkpoint that has none (older ones, and requests with no prompt).
    public var title: String {
        if !meta.label.isEmpty { return meta.label }
        switch meta.kind {
        case .agent: return "Before an agent request"
        case .manual: return "Checkpoint"
        case .beforeRestore: return "Before a restore"
        }
    }

    /// One line, trimmed and cut to `maxLabel` characters.
    static func clean(_ label: String) -> String {
        let oneLine = label.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(oneLine.prefix(maxLabel))
    }
}

public struct RestoreResult: Equatable, Sendable {
    /// The restored checkpoint's title.
    public let label: String
    /// The restored `fileOrder`.
    public let order: [String]
    /// The checkpoint taken first so the restore can be undone; nil for Undo, which takes none.
    public let beforeRestoreID: Int?
}
