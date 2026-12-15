import Foundation

/// The live card's line counts: what a `write_file` still being typed changes in the file it replaces.
public struct LiveWriteChange: Equatable, Sendable {
    public let added: Int
    /// Nil while typing: the old lines the model hasn't reached yet aren't removed, so no honest number exists.
    public let removed: Int?

    public init(added: Int, removed: Int?) { self.added = added; self.removed = removed }

    /// Midstream, the completed typed lines the old file doesn't have (cheap, never inflated by unchanged lines).
    /// Once final, the exact diff the file card will show. A new file (`old == nil`) counts every line as added.
    public static func compute(old: String?, typed: String, isFinal: Bool) -> LiveWriteChange {
        if isFinal {
            let change = LineDiff.compute(old: old, new: typed)
            return LiveWriteChange(added: change.added, removed: change.removed)
        }
        var lines = LineDiff.lines(typed)
        // "\r\n" is one Character, so `hasSuffix("\n")` misses a CRLF ending.
        if let last = typed.last, last != "\n", last != "\r\n" { lines.removeLast() }
        guard let old else { return LiveWriteChange(added: lines.count, removed: nil) }
        let unmatched = LineDiff.multisetCount(LineDiff.lines(old), lines).added
        return LiveWriteChange(added: unmatched, removed: nil)
    }

    /// "+3 lines", or "+2 −2 lines" once the removals are known.
    public var label: String {
        let plural = added == 1 && removed == nil ? "line" : "lines"
        return "+\(added)" + (removed.map { " −\($0)" } ?? "") + " \(plural)"
    }
}
