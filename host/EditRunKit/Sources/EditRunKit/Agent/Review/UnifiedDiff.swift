import Foundation

/// A unified diff of one text file, in the shape `git diff` prints, built on the standard library's line difference.
public enum UnifiedDiff {
    /// The diff from `before` to `after`, or an empty string when they match. A nil side is a file that doesn't exist
    /// there (added or deleted), diffed against nothing.
    public static func make(name: String, before: String?, after: String?, context: Int = 3) -> String {
        guard before != after else { return "" }
        let old = before.map(lines) ?? []
        let new = after.map(lines) ?? []
        let hunks = hunks(from: edits(old: old, new: new), context: max(context, 0))
        guard !hunks.isEmpty else { return "" }
        var out = "--- \(before == nil ? "/dev/null" : "a/\(name)")\n+++ \(after == nil ? "/dev/null" : "b/\(name)")\n"
        for hunk in hunks { out += hunk.text }
        return out
    }

    private enum Op { case keep(String), remove(String), add(String) }

    private static func lines(_ text: String) -> [String] {
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    /// The edit script: removals before insertions at each point, unchanged lines as context.
    private static func edits(old: [String], new: [String]) -> [Op] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var ops: [Op] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) { ops.append(.remove(old[i])); i += 1 }
            else if j < new.count, inserted.contains(j) { ops.append(.add(new[j])); j += 1 }
            else { ops.append(.keep(old[i])); i += 1; j += 1 }
        }
        return ops
    }

    private struct Hunk { let text: String }

    /// Groups the changed positions, each padded by `context` lines, merging any that touch or overlap.
    private static func hunks(from ops: [Op], context: Int) -> [Hunk] {
        let changed = ops.indices.filter { isChange(ops[$0]) }
        guard let first = changed.first else { return [] }
        var ranges: [ClosedRange<Int>] = []
        var current = max(0, first - context)...min(ops.count - 1, first + context)
        for index in changed.dropFirst() {
            let lower = max(0, index - context), upper = min(ops.count - 1, index + context)
            if lower <= current.upperBound + 1 { current = current.lowerBound...max(current.upperBound, upper) }
            else { ranges.append(current); current = lower...upper }
        }
        ranges.append(current)
        return ranges.map { range in
            let before = ops[..<range.lowerBound]
            let oldBefore = before.filter { if case .add = $0 { false } else { true } }.count
            let newBefore = before.filter { if case .remove = $0 { false } else { true } }.count
            let slice = ops[range]
            let oldCount = slice.filter { if case .add = $0 { false } else { true } }.count
            let newCount = slice.filter { if case .remove = $0 { false } else { true } }.count
            let header = "@@ -\(start(oldBefore, count: oldCount)),\(oldCount) +\(start(newBefore, count: newCount)),\(newCount) @@\n"
            return Hunk(text: header + slice.map(render).joined())
        }
    }

    private static func isChange(_ op: Op) -> Bool { if case .keep = op { false } else { true } }
    /// An empty side starts at the line before, as `git diff` prints it.
    private static func start(_ before: Int, count: Int) -> Int { count == 0 ? before : before + 1 }
    private static func render(_ op: Op) -> String {
        switch op {
        case .keep(let t): " \(t)\n"
        case .remove(let t): "-\(t)\n"
        case .add(let t): "+\(t)\n"
        }
    }
}
