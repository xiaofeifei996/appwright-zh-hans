import Foundation

/// Rules over fetched model lists.
public enum ModelCatalog {
    /// Today's default family for new chats.
    static let defaultFamily = "opus"

    /// The newest Opus-family model in the list (by release date, else list order, which Anthropic sends newest
    /// first). With no list yet, the last-used ID.
    public static func defaultModelID(in entries: [ModelListEntry], lastUsed: String?) -> String? {
        // `line` only: the docs say not to infer a line from the ID
        // (https://platform.claude.com/docs/en/api/models/list, checked 2026-12-08).
        let family = entries.filter { $0.family == defaultFamily }
        let dated = family.filter { $0.created != nil }
        if let newest = dated.max(by: { $0.created! < $1.created! }) { return newest.id }
        return family.first?.id ?? lastUsed ?? entries.first?.id
    }
}
