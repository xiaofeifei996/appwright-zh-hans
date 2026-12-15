import Foundation

/// What `-agent-e2e` saw of the live write card, and whether the line counts in the log match the scripted writes.
public struct AgentE2ELiveProgress: Codable, Equatable, Sendable {
    public struct ScriptedWrite: Equatable, Sendable {
        public let name: String
        public let contents: String
        public init(name: String, contents: String) { self.name = name; self.contents = contents }
    }

    public struct Count: Codable, Equatable, Sendable {
        public let name: String
        public let added: Int?
        public let removed: Int?
        public let expectedAdded: Int
        public let expectedRemoved: Int
    }

    /// File names the live card showed while they were being written.
    public let sawLiveCards: [String]
    public let counts: [Count]
    /// The log's `fileWritten` entries are exactly the scripted writes, in order.
    public let sameWrites: Bool

    public var countsMatch: Bool {
        sameWrites && counts.allSatisfy { $0.added == $0.expectedAdded && $0.removed == $0.expectedRemoved }
    }

    /// Each scripted write is diffed against the file it replaced: the earlier scripted write of that name, or the
    /// pre-request snapshot for the first one (no snapshot file means a new file).
    public static func evaluate(scripted: [ScriptedWrite], snapshot: [String: String], log: [AgentLogEntry],
                                sawLiveCards: [String]) -> AgentE2ELiveProgress {
        let logged = log.compactMap { entry -> (name: String, added: Int?, removed: Int?)? in
            if case .fileWritten(let name, _, let added, let removed) = entry.kind { (name, added, removed) } else { nil }
        }
        var current = snapshot
        var counts: [Count] = []
        for (index, write) in scripted.enumerated() {
            let change = LineDiff.compute(old: current[write.name], new: write.contents)
            current[write.name] = write.contents
            let entry = logged.indices.contains(index) ? logged[index] : nil
            counts.append(Count(name: write.name, added: entry?.added, removed: entry?.removed,
                                expectedAdded: change.added, expectedRemoved: change.removed))
        }
        return AgentE2ELiveProgress(sawLiveCards: sawLiveCards, counts: counts,
                                    sameWrites: logged.map(\.name) == scripted.map(\.name))
    }

    var reasons: [String] {
        var reasons: [String] = []
        if Set(sawLiveCards).isDisjoint(with: counts.map(\.name)) {
            reasons.append("the live card never appeared while a scripted file was being written")
        }
        if !sameWrites { reasons.append("the log's file writes differ from the scripted writes") }
        for count in counts where count.added != count.expectedAdded || count.removed != count.expectedRemoved {
            let got = count.added.map { "+\($0) −\(count.removed ?? 0)" } ?? "no counts"
            reasons.append("\(count.name) logged \(got), expected +\(count.expectedAdded) −\(count.expectedRemoved)")
        }
        return reasons
    }
}
