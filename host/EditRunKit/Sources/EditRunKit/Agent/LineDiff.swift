import Foundation

public enum DiffLine: Equatable, Sendable {
    case context(String)
    case added(String)
    case removed(String)
}

/// How a write changed a file: the line counts, and the first few changed lines for the expandable mini diff.
public struct LineChange: Equatable, Sendable {
    public let added: Int
    public let removed: Int
    /// At most `LineDiff.hunkCap` lines, starting at the first change (with up to two lines of context before it).
    public let hunk: [DiffLine]
    public init(added: Int, removed: Int, hunk: [DiffLine]) {
        self.added = added; self.removed = removed; self.hunk = hunk
    }
}

/// Line-based diff of a write. Pure and bounded: files above `lineCap` lines get a multiset count and no hunk.
public enum LineDiff {
    public static let hunkCap = 12
    public static let lineCap = 5_000
    private static let leadingContext = 2
    /// Bounds the LCS table (4 bytes a cell) to about 16 MB.
    private static let tableCap = 4_000_000

    public static func compute(old: String?, new: String, hunkCap: Int = hunkCap, lineCap: Int = lineCap) -> LineChange {
        let oldLines = old.map(lines) ?? []
        let newLines = lines(new)
        var prefix = 0
        while prefix < oldLines.count, prefix < newLines.count, oldLines[prefix] == newLines[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < oldLines.count - prefix, suffix < newLines.count - prefix,
              oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] { suffix += 1 }
        let oldMid = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newMid = Array(newLines[prefix..<(newLines.count - suffix)])

        guard oldMid.count <= lineCap, newMid.count <= lineCap, oldMid.count * newMid.count <= tableCap else {
            return multisetCount(oldMid, newMid)
        }
        let ops = edits(oldMid, newMid)
        let before = oldLines[max(0, prefix - leadingContext)..<prefix].map(DiffLine.context)
        let after = newLines[(newLines.count - suffix)...].map(DiffLine.context)
        let added = ops.filter { if case .added = $0 { true } else { false } }.count
        let removed = ops.filter { if case .removed = $0 { true } else { false } }.count
        // An identical rewrite has nothing to show, so it gets no hunk (context alone would make the card expand).
        let hunk = added + removed == 0 ? [] : Array((before + ops + after).prefix(hunkCap))
        return LineChange(added: added, removed: removed, hunk: hunk)
    }

    /// `\r\n` counts as `\n`, and a trailing newline ends the last line instead of starting an empty one.
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        if parts.last == "" { parts.removeLast() }
        return parts.map(String.init)
    }

    static func multisetCount(_ old: [String], _ new: [String]) -> LineChange {
        var counts: [String: Int] = [:]
        for line in old { counts[line, default: 0] += 1 }
        var added = 0
        for line in new {
            if let n = counts[line], n > 0 { counts[line] = n - 1 } else { added += 1 }
        }
        let removed = counts.values.reduce(0, +)
        return LineChange(added: added, removed: removed, hunk: [])
    }

    /// LCS edit script between two bounded line arrays (at most `lineCap` each, so the table stays small).
    private static func edits(_ a: [String], _ b: [String]) -> [DiffLine] {
        if a.isEmpty { return b.map(DiffLine.added) }
        if b.isEmpty { return a.map(DiffLine.removed) }
        let width = b.count + 1
        var table = [Int32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i * width + j] = a[i] == b[j]
                    ? table[(i + 1) * width + j + 1] + 1
                    : max(table[(i + 1) * width + j], table[i * width + j + 1])
            }
        }
        var ops: [DiffLine] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { ops.append(.context(a[i])); i += 1; j += 1 }
            else if table[(i + 1) * width + j] >= table[i * width + j + 1] { ops.append(.removed(a[i])); i += 1 }
            else { ops.append(.added(b[j])); j += 1 }
        }
        ops.append(contentsOf: a[i...].map(DiffLine.removed))
        ops.append(contentsOf: b[j...].map(DiffLine.added))
        return ops
    }
}
