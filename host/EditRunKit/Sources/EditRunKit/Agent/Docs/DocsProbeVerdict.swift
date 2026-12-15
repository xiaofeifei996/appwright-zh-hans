import Foundation

/// What `-docs-probe` records about one lookup. It keeps sizes and a title only, never the page text.
public struct DocsProbeEntry: Codable, Equatable, Sendable {
    public let path: String
    public let bytes: Int
    public let title: String
    public let hasAbstract: Bool
    public let cacheHit: Bool
    public init(path: String, bytes: Int, title: String, hasAbstract: Bool, cacheHit: Bool) {
        self.path = path; self.bytes = bytes; self.title = title; self.hasAbstract = hasAbstract; self.cacheHit = cacheHit
    }
}

/// Pass/fail for the keyless docs probe: two real fetches (SwiftUI Button, then the HIG's Buttons page), then Button
/// again, which must come from the cache. The probe is the canary for DocC schema drift.
public enum DocsProbeVerdict {
    public static let paths = ["documentation/swiftui/button", "design/human-interface-guidelines/buttons",
                               "documentation/swiftui/button"]

    /// The first line after the header's "path:" line is the abstract unless it is another section.
    public static func entry(path: String, page: DocsPage, cacheHit: Bool) -> DocsProbeEntry {
        let lines = page.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let candidate = lines.count > 2 ? lines[2] : ""
        let isAbstract = !candidate.isEmpty && !candidate.hasPrefix("Declaration:") && !candidate.hasPrefix("Availability:")
            && !candidate.hasPrefix("#")
        return DocsProbeEntry(path: path, bytes: page.text.utf8.count, title: page.title, hasAbstract: isAbstract,
                              cacheHit: cacheHit)
    }

    public static func evaluate(_ entries: [DocsProbeEntry]) -> (pass: Bool, reasons: [String]) {
        guard entries.count == paths.count else {
            return (false, ["\(entries.count) lookups completed, expected \(paths.count)"])
        }
        var reasons: [String] = []
        for entry in entries {
            if entry.bytes > DocCRenderConverter.maxBytes {
                reasons.append("\(entry.path) is \(entry.bytes) bytes, over the \(DocCRenderConverter.maxBytes) cap")
            }
            if entry.title.isEmpty { reasons.append("\(entry.path) has no title") }
            if !entry.hasAbstract { reasons.append("\(entry.path) has no abstract") }
        }
        if entries[0].cacheHit || entries[1].cacheHit {
            reasons.append("a first lookup came from the cache, so it proved nothing about the network")
        }
        if !entries[2].cacheHit { reasons.append("the repeated lookup of \(entries[2].path) missed the cache") }
        return (reasons.isEmpty, reasons)
    }
}
