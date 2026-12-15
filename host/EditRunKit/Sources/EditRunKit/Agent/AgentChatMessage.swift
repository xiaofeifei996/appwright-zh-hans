import Foundation

/// Builds the text of each user message after the first request of a chat.
public enum AgentChatMessage {
    /// The prefix (when the user edited files), the prompt, then the project's file list.
    /// Added and modified names follow `files` order; deleted names, which are no longer listed, follow alphabetically.
    /// The approved network domains, when there are any, follow the file list.
    /// The user's attachments, when there are any, are named in order right after the prompt; their content travels
    /// as separate blocks. The project's notes, when there are any, come last.
    public static func compose(prompt: String, files: [String], userChanged: FileHashes.Changes,
                               approvedDomains: [String] = [], attachments: [AttachmentRef] = [],
                               notes: String? = nil, buildSettingsChange: BuildSettings? = nil) -> String {
        var parts: [String] = []
        if let prefix = prefix(for: userChanged, order: files) { parts.append(prefix) }
        if let change = buildSettingsChange { parts.append("Build settings changed: \(change.summary).") }
        parts.append(prompt)
        if let line = attachmentsLine(for: attachments) { parts.append(line) }
        parts.append("The project currently contains these files:\n" + files.map { "- \($0)" }.joined(separator: "\n"))
        if let domains = approvedDomainsLine(for: approvedDomains) { parts.append(domains) }
        if let section = notesSection(for: notes) { parts.append(section) }
        return parts.joined(separator: "\n\n")
    }

    /// The project's notes as the last section of a message; nil when there are none. They ride in the user message, not
    /// the system prompt, so the cached prefix never changes.
    public static func notesSection(for notes: String?) -> String? {
        guard let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty else { return nil }
        return "Project notes:\n" + notes
    }

    /// "Attached (in order): 1. shot.png (image, 2.0 MB), 2. …"; nil when nothing is attached.
    public static func attachmentsLine(for attachments: [AttachmentRef]) -> String? {
        guard !attachments.isEmpty else { return nil }
        let items = attachments.enumerated().map { index, ref in
            "\(index + 1). \(ref.name) (\(ref.kind.rawValue), \(AssetSize.label(ref.bytes)))"
        }
        return "Attached (in order): " + items.joined(separator: ", ")
    }

    /// What the agent is told about the project's approved network domains, so it doesn't ask again; nil if none.
    public static func approvedDomainsLine(for domains: [String]) -> String? {
        domains.isEmpty ? nil : "Approved domains: " + domains.joined(separator: ", ")
    }

    /// The "Files changed by the user" line alone, for adding to a message that isn't a new prompt; nil if nothing changed.
    public static func userChangeNote(for changes: FileHashes.Changes, order: [String]) -> String? {
        prefix(for: changes, order: order)
    }

    private static func prefix(for changes: FileHashes.Changes, order: [String]) -> String? {
        guard !changes.isEmpty else { return nil }
        let live = Set(changes.added + changes.modified)
        let names = order.filter(live.contains) + changes.deleted.sorted().map { "\($0) (deleted)" }
        return "Files changed by the user since your last turn: " + names.joined(separator: ", ")
    }
}
