import Foundation

/// The context guard's one-time trim of the current request, applied to the messages before `boundary` in what the
/// API gets: a `write_file` or `edit_file` body that a later successful write, edit or delete of the same file
/// supersedes (a failed call changed nothing) becomes a stub, and so does a `read_file` result older than the file's
/// latest change. Every thinking block before the boundary goes too, as the stubs change the prefix they were signed against. The turn at the boundary (the one
/// whose tool call is still open) keeps its tool calls but loses its thinking: the prefix-check rule (plan D1) says a
/// change to any earlier message invalidates every later thinking block, and the trim changes earlier messages.
///
/// Only messages before the boundary are looked at, so what supersedes what never changes as the request goes on:
/// with a fixed boundary the output is stable, which costs one cache rewrite. A pure function, and idempotent.
enum ContextGuardTrimmer {
    private typealias Position = (message: Int, block: Int)
    private static let changingTools: Set<String> = ["write_file", AgentTools.editFileName, "delete_file"]
    private static let bodyTools: Set<String> = ["write_file", AgentTools.editFileName]

    static func trim(_ messages: [AgentMessage], through boundary: Int) -> [AgentMessage] {
        let end = min(max(boundary, 0), messages.count)
        let succeeded = Set(messages.prefix(end).flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(let id, _, false, _, _) = block { id } else { nil }
        })
        var latestChange: [String: Position] = [:]
        var calls: [String: (name: String, input: JSONValue?, at: Position)] = [:]
        for (m, message) in messages.prefix(end).enumerated() where message.role == .assistant {
            for (b, block) in message.content.enumerated() {
                guard case .toolUse(let id, let name, let input, _) = block else { continue }
                calls[id] = (name, input, (m, b))
                if changingTools.contains(name), succeeded.contains(id), let file = input?["name"]?.stringValue { latestChange[file] = (m, b) }
            }
        }
        func isSuperseded(_ file: String?, at position: Position) -> Bool {
            guard let file, let latest = latestChange[file] else { return false }
            return position < latest
        }
        let trimmed = messages.enumerated().map { m, message -> AgentMessage in
            guard m < end else { return message }
            return AgentMessage(role: message.role, content: message.content.enumerated().map { b, block in
                switch block {
                case .toolUse(_, let name, let input, _) where bodyTools.contains(name):
                    return isSuperseded(input?["name"]?.stringValue, at: (m, b)) ? FileStubs.stubbingInput(of: block) : block
                case .toolResult(let id, _, _, _, _):
                    guard let call = calls[id], call.name == "read_file",
                          isSuperseded(call.input?["name"]?.stringValue, at: call.at) else { return block }
                    return FileStubs.stubbingResult(block, of: call.name, input: call.input)
                default:
                    return block
                }
            })
        }
        // The turn at the boundary was thought against the untrimmed history, so its thinking goes too: still a
        // leading run, which the API allows leaving out.
        return ThinkingHistoryStripper.strip(trimmed, before: min(end + 1, messages.count))
    }
}
