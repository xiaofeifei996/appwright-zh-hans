import Testing
import Foundation
@testable import EditRunKit

private func use(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func result(_ id: String, _ text: String, error: Bool = false) -> ContentBlock {
    .toolResult(toolUseID: id, text: text, isError: error)
}
private func user(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .user, content: blocks) }
private func assistant(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .assistant, content: blocks) }
private let thinking = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"c2ln"}"#))
private let redacted = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"redacted_thinking","data":"eA=="}"#))

/// One earlier request (read, write, edit, build) and a current one that does the same.
private func thread() -> [AgentMessage] {
    func request(_ tag: String) -> [AgentMessage] {
        [user(.text("make it \(tag)")),
         assistant(thinking, use("r\(tag)", "read_file", #"{"name":"A.swift"}"#),
                   use("w\(tag)", "write_file", #"{"name":"B.swift","contents":"line 1\nline 2\nline 3\n"}"#),
                   use("e\(tag)", "edit_file", #"{"name":"A.swift","edits":[{"old_text":"a\nb","new_text":"c","replace_all":true}]}"#),
                   use("b\(tag)", "build", "{}")),
         user(result("r\(tag)", "struct A {}\n// two\n"), result("w\(tag)", "Wrote B.swift (21 bytes)."),
              result("e\(tag)", "Wrote A.swift (12 bytes)."),
              result("b\(tag)", "Build failed with 1 error:\nA.swift:1:1: error: boom\n  1 | struct A {}", error: true)),
         assistant(redacted, .text("Done."))]
    }
    return request("1") + request("2")
}
private let currentStart = 4

@Suite struct FileHistoryCompactorTests {
    @Test func earlierRequestsFileBodiesBecomeStubs() throws {
        let compacted = FileHistoryCompactor.compact(thread(), before: currentStart)
        guard case .toolUse(_, _, let write?, let raw) = compacted[1].content[2],
              case .toolUse(_, _, let edit?, _) = compacted[1].content[3] else { Issue.record("shape"); return }
        #expect(write["contents"] == .string("[wrote B.swift, 3 lines]"))
        #expect(write["name"] == .string("B.swift"))
        #expect(raw == write.serialized(), "the raw input matches what is sent")
        #expect(edit["edits"] == .array([.object(["old_text": .string("[2 lines]"), "new_text": .string("[1 line]"),
                                                  "replace_all": .bool(true)])]))
        #expect(compacted[2].content[0] == result("r1", "[read A.swift, 2 lines — call read_file for the current contents]"))
        #expect(compacted[2].content[1] == result("w1", "Wrote B.swift (21 bytes)."))
        #expect(compacted[2].content[3] == result("b1", "Build failed with 1 error:", error: true))
    }

    @Test func theCurrentRequestIsUntouched() {
        let original = thread()
        let compacted = FileHistoryCompactor.compact(original, before: currentStart)
        #expect(Array(compacted[currentStart...]) == Array(original[currentStart...]))
        #expect(FileHistoryCompactor.compact(original, before: 0) == original)
    }

    @Test func compactingTwiceGivesTheSameMessages() {
        let once = FileHistoryCompactor.compact(thread(), before: currentStart)
        #expect(FileHistoryCompactor.compact(once, before: currentStart) == once)
    }

    @Test func errorResultsOtherThanBuildsAndThinkingBlocksAreUntouched() {
        let messages = [user(.text("go")),
                        assistant(thinking, use("r", "read_file", #"{"name":"Nope.swift"}"#)),
                        user(result("r", "No file named Nope.swift.", error: true)),
                        assistant(.text("ok")), user(.text("next"))]
        let compacted = FileHistoryCompactor.compact(messages, before: 4)
        #expect(compacted == messages)
    }
}

@Suite struct ThinkingHistoryStripperTests {
    @Test func everyThinkingBlockBeforeTheRequestIsRemovedAndLaterOnesStayByteEqual() {
        let original = thread()
        let stripped = ThinkingHistoryStripper.strip(original, before: currentStart)
        #expect(!Array(stripped[..<currentStart]).containsThinking)
        #expect(stripped[1].content.count == original[1].content.count - 1)
        #expect(Array(stripped[currentStart...]) == Array(original[currentStart...]))
    }

    @Test func anAssistantMessageOfOnlyThinkingKeepsAPlaceholder() {
        let messages = [user(.text("a")), assistant(thinking), user(.text("b"))]
        let stripped = ThinkingHistoryStripper.strip(messages, before: 2)
        #expect(stripped[1].role == .assistant)
        #expect(stripped[1].content.count == 1)
        guard case .text(let text) = stripped[1].content[0] else { Issue.record("no placeholder"); return }
        #expect(!text.isEmpty)
    }
}
