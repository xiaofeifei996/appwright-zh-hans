import Testing
import Foundation
@testable import EditRunKit

private typealias Verdict = AgentChatHistoryE2EVerdict
private typealias Files = AgentChatE2EVerdict.FileState

private let aID = UUID(), bID = UUID()
private let promptA = "Chat A: a counter"
private let promptB = "Chat B: a banner"
private let prefix = AgentPrefix(system: "system", tools: [])

private func files(_ hashes: [String: String]) -> Files { Files(order: hashes.keys.sorted(), hashes: hashes) }
private func user(_ text: String) -> AgentMessage { AgentMessage(role: .user, content: [.text(text)]) }
private func assistant(_ text: String) -> AgentMessage { AgentMessage(role: .assistant, content: [.text(text)]) }

private let thinkingOK = AgentMessage(role: .assistant, content: [.opaque(.object(["type": .string("thinking"), "signature": .string("s")])), .text("ok")])
private let messagesAfterA2 = [user(promptA), thinkingOK, user("more"), assistant("ok")]
/// What request 3 sends: earlier requests' thinking is left out (APIHistory), the rest is unchanged.
private func sent(_ messages: [AgentMessage]) -> [AgentMessage] { APIHistory.compact(messages, requestStart: messagesAfterA2.count) }
private let afterA2 = files(["ContentView.swift": "h2"])
private let afterB = files(["ContentView.swift": "h2", "Banner.swift": "b1"])

private func good() -> Verdict.Observation {
    Verdict.Observation(
        chatAID: aID, chatBID: bID, promptA: promptA, promptB: promptB,
        chats: [.init(id: aID, title: promptA, titleSource: .prompt, requestCount: 3, isCurrent: true),
                .init(id: bID, title: "Banner View", titleSource: .model, requestCount: 1, isCurrent: false)],
        requestOutcomesA: ["succeeded", "succeeded", "succeeded"], requestOutcomesB: ["succeeded"],
        activeChatID: aID, activeRequestCount: 3,
        filesAfterA2: afterA2, filesAfterB: afterB, filesBeforeA3: afterB,
        filesAfterA3: files(["ContentView.swift": "h3", "Banner.swift": "b1"]), filesAfterUndo: afterB,
        threadAfterA2: AgentThread(model: "m", messages: messagesAfterA2, prefix: prefix),
        activeThreadAfterA3: AgentThread(model: "m", messages: messagesAfterA2 + [user("Files changed by the user since your last turn: Banner.swift\n\nthird"), assistant("done")], prefix: prefix),
        thirdRequestFirstSend: sent(messagesAfterA2 + [user("Files changed by the user since your last turn: Banner.swift\n\nthird")]),
        thirdRequestSystem: "system",
        archivedB: .init(requestCount: 1, messageCount: 2, snapshotCount: 1), expectedBMessageCount: 2,
        sessionLastError: nil)
}

@Suite struct AgentChatHistoryE2EVerdictTests {
    @Test func aGoodObservationPasses() {
        let result = Verdict.evaluate(good())
        #expect(result.pass, "\(result.reasons)")
    }

    private func fails(_ mutate: (inout Verdict.Observation) -> Void, mentioning word: String,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        var o = good()
        mutate(&o)
        let result = Verdict.evaluate(o)
        #expect(!result.pass && result.reasons.contains { $0.localizedCaseInsensitiveContains(word) },
                "expected a failure mentioning \(word): \(result.reasons)", sourceLocation: sourceLocation)
    }

    @Test func aFailedRequestFails() { fails({ $0.requestOutcomesA[1] = "failed" }, mentioning: "outcome") }
    @Test func aMissingChatFails() { fails({ $0.chats.removeLast() }, mentioning: "chats") }
    @Test func theWrongCurrentChatFails() {
        fails({ $0.chats = [$0.chats[1], $0.chats[0]].map { var c = $0; c.isCurrent.toggle(); return c } }, mentioning: "current")
    }
    @Test func anUntitledChatFails() {
        fails({ $0.chats[1].title = nil; $0.chats[1].titleSource = nil }, mentioning: "title")
    }
    @Test func aPromptTitleThatIsNotTheFirstPromptFails() {
        fails({ $0.chats[0].title = "Something else" }, mentioning: "title")
    }
    @Test func aWrongRequestCountFails() { fails({ $0.activeRequestCount = 2 }, mentioning: "request") }
    @Test func theWrongActiveChatFails() { fails({ $0.activeChatID = bID }, mentioning: "active") }
    @Test func reopenChangingTheFilesFails() {
        fails({ $0.filesBeforeA3 = afterA2 }, mentioning: "reopen")
    }
    @Test func requestThreeNotChangingContentViewFails() {
        fails({ $0.filesAfterA3 = afterB }, mentioning: "request 3")
    }
    @Test func undoNotRestoringTheFilesFails() {
        fails({ $0.filesAfterUndo = files(["ContentView.swift": "h3", "Banner.swift": "b1"]) }, mentioning: "undo")
    }
    @Test func undoRestoringAFileFromTheWrongChatFails() {
        fails({ $0.filesAfterUndo = files(["ContentView.swift": "h1", "Banner.swift": "b1"]) }, mentioning: "undo")
    }
    @Test func requestThreeNotStartingFromAsHistoryFails() {
        fails({ $0.thirdRequestFirstSend = [user("fresh")] }, mentioning: "history")
    }
    @Test func bsMessagesLeakingIntoAFails() {
        fails({ $0.thirdRequestFirstSend = ($0.thirdRequestFirstSend ?? []) + [user(promptB)] }, mentioning: "chat b")
    }
    @Test func aChangedPrefixFails() {
        fails({ $0.activeThreadAfterA3?.prefix = AgentPrefix(system: "other", tools: []) }, mentioning: "prefix")
    }
    @Test func aBackendSystemPromptThatIsNotAsPrefixFails() {
        fails({ $0.thirdRequestSystem = "something newer" }, mentioning: "prefix")
    }
    @Test func theUserChangeNoteMissingFails() {
        fails({ $0.thirdRequestFirstSend = Array(messagesAfterA2) + [user("third")] }, mentioning: "banner.swift")
    }
    @Test func aDamagedArchivedBFails() {
        fails({ $0.archivedB = .init(requestCount: 0, messageCount: 0, snapshotCount: 0) }, mentioning: "chat b")
    }
    @Test func aSessionErrorFails() { fails({ $0.sessionLastError = "boom" }, mentioning: "error") }
}
