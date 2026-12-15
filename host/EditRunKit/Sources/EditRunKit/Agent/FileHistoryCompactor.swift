import Foundation

/// Replaces file bodies from earlier requests with one-line stubs in the messages sent to the API, so a long chat
/// doesn't re-send every file it ever wrote or read: `write_file` and `edit_file` inputs, `read_file` results, and
/// build results (cut to their first line). Only messages before the current request change, which keeps the
/// prompt-cache prefix stable while a request runs; `ThinkingHistoryStripper` removes the thinking those changes would
/// invalidate. A pure function of its input: the stored thread keeps everything, and compacting twice is a no-op.
enum FileHistoryCompactor {
    static func compact(_ messages: [AgentMessage], before requestStart: Int) -> [AgentMessage] {
        guard requestStart > 0 else { return messages }
        var calls: [String: (name: String, input: JSONValue?)] = [:]
        return messages.enumerated().map { index, message in
            guard index < requestStart else { return message }
            for case .toolUse(let id, let name, let input, _) in message.content { calls[id] = (name, input) }
            return AgentMessage(role: message.role, content: message.content.map { block in
                switch block {
                case .toolUse: FileStubs.stubbingInput(of: block)
                case .toolResult(let id, _, _, _, _): calls[id].map { FileStubs.stubbingResult(block, of: $0.name, input: $0.input) } ?? block
                default: block
                }
            })
        }
    }
}

/// The stubs that stand in for file bodies the model has already seen, shared by the history compactor and the
/// context guard. Every stub starts with "[" and is recognised, so stubbing is idempotent.
enum FileStubs {
    /// A `write_file` input's contents, or each `edit_file` edit's texts, as line counts. Anything else is unchanged.
    static func stubbingInput(of block: ContentBlock) -> ContentBlock {
        guard case .toolUse(let id, let name, let input?, _) = block, case .object(let members) = input else { return block }
        let stubbed: [JSONValue.Member]
        switch name {
        case "write_file":
            let file = input["name"]?.stringValue ?? "the file"
            stubbed = members.map { member in
                guard member.key == "contents", let text = member.value.stringValue, !isWriteStub(text) else { return member }
                return .init(key: member.key, value: .string("[wrote \(file), \(lineCount(text))]"))
            }
        case AgentTools.editFileName:
            stubbed = members.map { member in
                guard member.key == "edits", case .array(let edits) = member.value else { return member }
                return .init(key: member.key, value: .array(edits.map(stubbingEdit)))
            }
        default: return block
        }
        let new = JSONValue.object(stubbed)
        return new == input ? block : .toolUse(id: id, name: name, input: new, rawInput: new.serialized())
    }

    /// A successful `read_file` result as a one-line stub, and a build result as its first line. Other results,
    /// errors included, are unchanged.
    static func stubbingResult(_ block: ContentBlock, of tool: String, input: JSONValue?) -> ContentBlock {
        guard case .toolResult(let id, let text, let isError, let attachment, let screenshots) = block else { return block }
        let stub: String
        switch tool {
        case "read_file" where !isError:
            guard let file = input?["name"]?.stringValue, !text.hasPrefix(readStubPrefix(file)) else { return block }
            stub = readStub(file: file, text: text)
        case "build":
            stub = String(text.prefix { $0 != "\n" })
        default: return block
        }
        return stub == text ? block
            : .toolResult(toolUseID: id, text: stub, isError: isError, attachment: attachment, screenshots: screenshots)
    }

    static func readStub(file: String, text: String) -> String {
        readStubPrefix(file) + "\(lineCount(text)) — call read_file for the current contents]"
    }

    private static func readStubPrefix(_ file: String) -> String { "[read \(file), " }

    private static func stubbingEdit(_ edit: JSONValue) -> JSONValue {
        guard case .object(let members) = edit else { return edit }
        return .object(members.map { member in
            guard ["old_text", "new_text"].contains(member.key), let text = member.value.stringValue, !isCountStub(text) else { return member }
            return .init(key: member.key, value: .string("[\(lineCount(text))]"))
        })
    }

    private static func lineCount(_ text: String) -> String {
        let count = max(LineDiff.lines(text).count, text.isEmpty ? 0 : 1)
        return "\(count) line\(count == 1 ? "" : "s")"
    }

    private static func isWriteStub(_ text: String) -> Bool { text.hasPrefix("[wrote ") && text.hasSuffix("]") && !text.contains("\n") }

    /// "[3 lines]" or "[1 line]".
    private static func isCountStub(_ text: String) -> Bool {
        guard text.hasPrefix("["), text.hasSuffix(" line]") || text.hasSuffix(" lines]") else { return false }
        return text.dropFirst().prefix { $0 != " " }.allSatisfy(\.isNumber)
    }
}
