import Testing
import Foundation
@testable import EditRunKit

private func use(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func write(_ id: String, _ file: String, _ body: String) -> ContentBlock {
    use(id, "write_file", #"{"name":"\#(file)","contents":\#(JSONValue.string(body).serialized())}"#)
}
private func result(_ id: String, _ text: String) -> ContentBlock { .toolResult(toolUseID: id, text: text, isError: false) }
private func user(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .user, content: blocks) }
private func assistant(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .assistant, content: blocks) }
private let thinking = ContentBlock.opaque(try! JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"c2ln"}"#))

private func contents(_ block: ContentBlock) -> String? {
    if case .toolUse(_, _, let input, _) = block { input?["contents"]?.stringValue } else { nil }
}

/// One request: read A, write A twice, read A after the last write, edit B then delete it, and a turn past the boundary.
private func thread() -> [AgentMessage] {
    [user(.text("go")),
     assistant(thinking, use("r1", "read_file", #"{"name":"A.swift"}"#), write("w1", "A.swift", "v1\n"),
               use("e1", "edit_file", #"{"name":"B.swift","edits":[{"old_text":"x","new_text":"y"}]}"#)),
     user(result("r1", "old A\n"), result("w1", "Wrote A.swift (3 bytes)."), result("e1", "Wrote B.swift (2 bytes).")),
     assistant(thinking, write("w2", "A.swift", "v2\n"), use("d1", "delete_file", #"{"name":"B.swift"}"#),
               use("r2", "read_file", #"{"name":"A.swift"}"#)),
     user(result("w2", "Wrote A.swift (3 bytes)."), result("d1", "Deleted B.swift."), result("r2", "v2\n")),
     assistant(thinking, write("w3", "A.swift", "v3\n")),
     user(result("w3", "Wrote A.swift (3 bytes)."))]
}
private let boundary = 5

@Suite struct ContextGuardTrimmerTests {
    @Test func bodiesSupersededByALaterWriteBeforeTheBoundaryBecomeStubs() {
        let trimmed = ContextGuardTrimmer.trim(thread(), through: boundary)
        #expect(contents(trimmed[1].content[1]) == "[wrote A.swift, 1 line]", "v1 is superseded by v2")
        #expect(contents(trimmed[3].content[0]) == "v2\n", "v2 is the latest write before the boundary")
        guard case .toolUse(_, _, let edit?, _) = trimmed[1].content[2] else { Issue.record("no edit"); return }
        #expect(edit["edits"]?.serialized() == #"[{"old_text":"[1 line]","new_text":"[1 line]"}]"#, "deleted later")
    }

    @Test func readsOlderThanTheLatestWriteBecomeStubsAndNewerOnesStay() {
        let trimmed = ContextGuardTrimmer.trim(thread(), through: boundary)
        #expect(trimmed[2].content[0] == result("r1", "[read A.swift, 1 line — call read_file for the current contents]"))
        #expect(trimmed[4].content[2] == result("r2", "v2\n"))
    }

    @Test func thinkingThroughTheBoundaryTurnGoesAndEverythingAfterItStays() {
        // The boundary turn's thinking was signed against the untrimmed history. The API's prefix check (plan D1)
        // invalidates every thinking block after a changed earlier message, so it goes too: still a leading run.
        let original = thread()
        let trimmed = ContextGuardTrimmer.trim(original, through: boundary)
        #expect(!Array(trimmed.prefix(boundary + 1)).containsThinking)
        #expect(trimmed[boundary].content == original[boundary].content.filter { !ThinkingHistoryStripper.isThinking($0) })
        #expect(Array(trimmed[(boundary + 1)...]) == Array(original[(boundary + 1)...]))
    }

    @Test func aFailedLaterWriteEditOrDeleteDoesNotSupersedeAnEarlierBody() {
        // Each later change of A.swift fails (error result, or no result at all), so the first body is still the file.
        let messages = [user(.text("go")),
                        assistant(write("w1", "A.swift", "v1\n")), user(result("w1", "Wrote A.swift (3 bytes).")),
                        assistant(write("w2", "A.swift", "v2\n"), use("e1", "edit_file", #"{"name":"A.swift","edits":[]}"#),
                                  use("d1", "delete_file", #"{"name":"A.swift"}"#)),
                        user(.toolResult(toolUseID: "w2", text: "Could not write.", isError: true),
                             .toolResult(toolUseID: "e1", text: "old_text not found.", isError: true)),
                        assistant(use("b1", "build", "{}"))]
        let trimmed = ContextGuardTrimmer.trim(messages, through: 5)
        #expect(contents(trimmed[1].content[0]) == "v1\n", "failed or unanswered changes supersede nothing")
        #expect(contents(trimmed[3].content[0]) == "v2\n")
    }

    @Test func aSuccessfulLaterWriteStillSupersedesEvenWhenAnEarlierOneFailed() {
        let messages = [user(.text("go")),
                        assistant(write("w1", "A.swift", "v1\n")), user(result("w1", "Wrote A.swift (3 bytes).")),
                        assistant(write("w2", "A.swift", "v2\n")),
                        user(.toolResult(toolUseID: "w2", text: "Could not write.", isError: true)),
                        assistant(write("w3", "A.swift", "v3\n")), user(result("w3", "Wrote A.swift (3 bytes).")),
                        assistant(use("b1", "build", "{}"))]
        let trimmed = ContextGuardTrimmer.trim(messages, through: 7)
        #expect(contents(trimmed[1].content[0]) == "[wrote A.swift, 1 line]")
        #expect(contents(trimmed[3].content[0]) == "[wrote A.swift, 1 line]", "w3 supersedes it too")
        #expect(contents(trimmed[5].content[0]) == "v3\n")
    }

    @Test func trimmingIsIdempotent() {
        let once = ContextGuardTrimmer.trim(thread(), through: boundary)
        #expect(ContextGuardTrimmer.trim(once, through: boundary) == once)
    }
}

// MARK: Steer text

private let steerText = "The user added this while you were working:\n\nmake it blue"

/// A thread whose first round's results carry a steer block after the tool results, then a write that supersedes the
/// first body, so the trim has real work to do around the steer message.
private func steeredThread() -> [AgentMessage] {
    [user(.text("go")),
     assistant(thinking, write("w1", "A.swift", "v1\n"), use("r1", "read_file", #"{"name":"A.swift"}"#)),
     user(result("w1", "Wrote A.swift (3 bytes)."), result("r1", "v1\n"), .text(steerText)),
     assistant(thinking, write("w2", "A.swift", "v2\n")),
     user(result("w2", "Wrote A.swift (3 bytes)."), .text(steerText + " again")),
     assistant(thinking, write("w3", "A.swift", "v3\n")),
     user(result("w3", "Wrote A.swift (3 bytes)."))]
}

@Suite struct SteerTextHistoryTests {
    @Test func theGuardsTrimKeepsEverySteerBlockVerbatimInPlace() {
        let original = steeredThread()
        let trimmed = ContextGuardTrimmer.trim(original, through: 5)
        #expect(trimmed[2].content.last == .text(steerText), "before the boundary, among stubbed results")
        #expect(trimmed[4].content.last == .text(steerText + " again"))
        #expect(trimmed[2].content.count == 3 && trimmed[4].content.count == 2, "no block dropped")
        #expect(trimmed[1].content.compactMap(contents).first == "[wrote A.swift, 1 line]", "the trim did run around it")
    }

    @Test func theAPIHistoryKeepsSteerBlocksOfEarlierRequestsAndTheCurrentOneThroughEveryCompactor() {
        let original = steeredThread()
        for start in [0, 3, original.count - 1] {
            for boundary in [nil, 3, 5] as [Int?] {
                let sent = APIHistory.compact(original, requestStart: start, guardBoundary: boundary)
                #expect(sent.count == original.count)
                #expect(sent[2].content.last == .text(steerText), "requestStart \(start), boundary \(String(describing: boundary))")
                #expect(sent[4].content.last == .text(steerText + " again"))
            }
        }
    }
}
