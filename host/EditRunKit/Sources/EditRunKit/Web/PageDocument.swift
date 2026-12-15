import Foundation

/// A page reduced to what the model reads: sections of compact Markdown and one numbered link table. Codable so the
/// cache can hold it and slices never need the network again.
public struct PageDocument: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Sendable {
        /// Nil for the text before the first heading.
        public let heading: String?
        /// 1...6, or 0 for the intro.
        public let level: Int
        /// The section's Markdown, starting with its heading line when it has one.
        public let markdown: String

        public init(heading: String?, level: Int, markdown: String) {
            self.heading = heading; self.level = level; self.markdown = markdown
        }
    }

    public struct Link: Codable, Equatable, Sendable {
        public let text: String
        public let url: String

        public init(text: String, url: String) { self.text = text; self.url = url }
    }

    public let title: String
    public let finalURL: String
    public let sections: [Section]
    public let links: [Link]

    public init(title: String, finalURL: String, sections: [Section], links: [Link]) {
        self.title = title; self.finalURL = finalURL; self.sections = sections; self.links = links
    }

    /// Characters of readable text across all sections.
    public var characterCount: Int { sections.reduce(0) { $0 + $1.markdown.count } }
}
