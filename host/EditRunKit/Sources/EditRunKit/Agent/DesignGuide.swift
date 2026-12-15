import Foundation

/// Supplies the text of one bundled design-guide topic. The app reads Markdown from its bundle; tests inject stubs.
public protocol DesignGuideProviding: Sendable {
    func text(for slug: String) -> String?
}

/// The two read-only reference sources the agent can consult. Nil in the runner means "not available here".
public struct AgentReference: Sendable {
    public let guide: DesignGuideProviding
    public let docs: AppleDocsLookup
    public init(guide: DesignGuideProviding, docs: AppleDocsLookup) {
        self.guide = guide; self.docs = docs
    }
}

/// The fixed topic list, generated from `host/Resources/DesignGuide/index.json` (`DesignGuideTopics.generated.swift`).
/// The system prompt is built from it, so it stays static and cacheable.
public enum DesignGuideCatalog {
    public struct Topic: Equatable, Sendable {
        public let slug: String
        public let title: String
        public let oneLine: String
    }

    public static func read(_ slug: String, from provider: DesignGuideProviding) -> Result<String, ToolInputError> {
        let known = topics.contains { $0.slug == slug }
        if known, let text = provider.text(for: slug) { return .success(text) }
        let list = topics.map(\.slug).joined(separator: ", ")
        return .failure(ToolInputError(known
            ? "The design guide topic \"\(slug)\" couldn't be loaded. Topics: \(list)."
            : "Unknown topic \"\(slug)\". Topics: \(list)."))
    }
}
