import Foundation

/// Pass/fail for `-agent-chat-e2e`: two scripted requests on one chat, then Undo. Request 2 edits `ContentView.swift`
/// and succeeds; Undo must put the files back exactly as request 1 left them, and the model must have been shown
/// request 1's messages (opaque blocks included) when request 2 started.
///
/// With a `QuestionObservation`, each request also asks one batch of questions. Request 1's is answered in process;
/// request 2's is left pending while the app is killed and relaunched, then answered and finished by the new process.
public enum AgentChatE2EVerdict {
    /// The project's files at one moment: `fileOrder` plus a content hash per file.
    public struct FileState: Equatable, Sendable {
        public let order: [String]
        public let hashes: [String: String]
        public init(order: [String], hashes: [String: String]) { self.order = order; self.hashes = hashes }
    }

    /// What the run flow observed: the capture files of request 1's crashed run, and whether the guest was left open.
    public struct RunObservation: Sendable {
        /// The crashed run's folder holds `guest-output.txt`.
        public let crashRunHasOutputFile: Bool
        /// The crash reason line in that run's `result.json` (`launch.crash`); nil if there was none.
        public let crashRecordedInResult: String?
        /// For each request, the guest was showing when the request ended (the final check leaves a healthy app open).
        public let appOpenAfterRequest: [Bool]

        public init(crashRunHasOutputFile: Bool, crashRecordedInResult: String?, appOpenAfterRequest: [Bool]) {
            self.crashRunHasOutputFile = crashRunHasOutputFile; self.crashRecordedInResult = crashRecordedInResult
            self.appOpenAfterRequest = appOpenAfterRequest
        }
    }

    /// What the question flow observed across the kill and relaunch.
    public struct QuestionObservation: Sendable {
        /// The answers given to each request's one ask, in request order.
        public let expectedAnswers: [[AgentAnswer]]
        /// `thread.json` as the app left it when killed during request 2's ask; nil if it couldn't be read.
        public let threadAtKill: AgentThread?
        /// The messages the relaunched app's backend received on its first turn; nil if it sent none.
        public let firstSendAfterResume: [AgentMessage]?
        /// The relaunched chat found the pending ask in the saved thread.
        public let resumedFromPendingAsk: Bool

        public init(expectedAnswers: [[AgentAnswer]], threadAtKill: AgentThread?, firstSendAfterResume: [AgentMessage]?,
                    resumedFromPendingAsk: Bool) {
            self.expectedAnswers = expectedAnswers; self.threadAtKill = threadAtKill
            self.firstSendAfterResume = firstSendAfterResume; self.resumedFromPendingAsk = resumedFromPendingAsk
        }
    }

    /// What the network-access flow observed: request 1 asks for a domain and the scripted user approves it, request 2
    /// asks for the same domain after the relaunch and is answered without waiting.
    public struct NetworkObservation: Sendable {
        /// The card the scripted user was shown for request 1's ask.
        public let expectedCard: NetworkApproval
        public let shownCard: NetworkApproval?
        /// The project's approved domains once request 1 finished.
        public let allowedDomainsAfterRequest1: [String]
        /// Every project source file after request 1, joined.
        public let sourceAfterRequest1: String
        /// The packaged guest's Info.plist says `NSAppTransportSecurity.NSAllowsLocalNetworking`; nil if it couldn't be read.
        public let guestAllowsLocalNetworking: Bool?

        public init(expectedCard: NetworkApproval, shownCard: NetworkApproval?, allowedDomainsAfterRequest1: [String],
                    sourceAfterRequest1: String, guestAllowsLocalNetworking: Bool?) {
            self.expectedCard = expectedCard; self.shownCard = shownCard
            self.allowedDomainsAfterRequest1 = allowedDomainsAfterRequest1
            self.sourceAfterRequest1 = sourceAfterRequest1; self.guestAllowsLocalNetworking = guestAllowsLocalNetworking
        }
    }

    public struct Observation: Sendable {
        /// The outcome label of each request, in order.
        public let requestOutcomes: [String]
        public let filesAfterRequest1: FileState
        public let filesAfterRequest2: FileState
        public let filesAfterUndo: FileState
        /// The thread's messages when request 1 finished.
        public let threadMessagesAfterRequest1: [AgentMessage]
        /// The messages the backend received on request 2's first turn; nil if there was no such turn.
        public let secondRequestFirstSend: [AgentMessage]?
        /// `thread.json` as read back from disk after Undo; nil if it couldn't be read.
        public let persistedThread: AgentThread?
        /// Launches recorded by the whole run.
        public let launchCount: Int
        /// The launch count each time a request asked the chat for a launch after it ended. The final check already
        /// launched (and left open) the app, so this must be empty.
        public let launchCountsAtLaunchRequest: [Int]
        /// The chat session's `lastError` at the end (a refused or failed launch sets it); nil when clean.
        public let sessionLastError: String?
        /// The project's icon once request 1 finished, as read back from its manifest.
        public let iconAfterRequest1: AppIcon?
        /// The project's display name once request 1 finished (the project starts with an automatic placeholder name).
        public let nameAfterRequest1: String?
        /// Set when the run scripted questions; nil skips the question checks.
        public let questions: QuestionObservation?
        /// Set when the run scripted app runs; nil skips the run checks.
        public let runs: RunObservation?
        /// Set when the run scripted network access; nil skips the network checks.
        public let network: NetworkObservation?

        public init(requestOutcomes: [String], filesAfterRequest1: FileState, filesAfterRequest2: FileState,
                    filesAfterUndo: FileState, threadMessagesAfterRequest1: [AgentMessage],
                    secondRequestFirstSend: [AgentMessage]?, persistedThread: AgentThread?, launchCount: Int,
                    launchCountsAtLaunchRequest: [Int], sessionLastError: String?, iconAfterRequest1: AppIcon?, nameAfterRequest1: String? = nil,
                    questions: QuestionObservation? = nil, runs: RunObservation? = nil,
                    network: NetworkObservation? = nil) {
            self.network = network
            self.runs = runs
            self.iconAfterRequest1 = iconAfterRequest1
            self.nameAfterRequest1 = nameAfterRequest1
            self.questions = questions
            self.requestOutcomes = requestOutcomes; self.filesAfterRequest1 = filesAfterRequest1
            self.filesAfterRequest2 = filesAfterRequest2; self.filesAfterUndo = filesAfterUndo
            self.threadMessagesAfterRequest1 = threadMessagesAfterRequest1
            self.secondRequestFirstSend = secondRequestFirstSend; self.persistedThread = persistedThread
            self.launchCount = launchCount
            self.launchCountsAtLaunchRequest = launchCountsAtLaunchRequest
            self.sessionLastError = sessionLastError
        }
    }

    public static let expectedRequests = 2
    /// Request 1's crashing run and its final check, then request 2's final check.
    public static let expectedLaunches = 3
    /// What request 1's script sets with `set_app_icon`.
    public static let expectedIcon = AppIcon(symbol: "checkmark.seal.fill", tint: .indigo)
    /// What request 1's script passes as `set_app_icon`'s `name`.
    public static let expectedName = "Tally"

    public static func evaluate(_ o: Observation) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        if o.requestOutcomes.count != expectedRequests {
            reasons.append("\(o.requestOutcomes.count) requests ran, expected \(expectedRequests)")
        }
        if o.iconAfterRequest1 != expectedIcon {
            let got = o.iconAfterRequest1.map { "\($0.symbol) / \($0.tint.rawValue)" } ?? "none"
            reasons.append("the app icon after request 1 was \(got), expected \(expectedIcon.symbol) / \(expectedIcon.tint.rawValue): set_app_icon didn't persist it")
        }
        if o.nameAfterRequest1 != expectedName {
            reasons.append("the app name after request 1 was \(o.nameAfterRequest1 ?? "none"), expected \(expectedName): set_app_icon's name didn't rename the project")
        }
        for (index, outcome) in o.requestOutcomes.enumerated() where outcome != "succeeded" {
            reasons.append("request \(index + 1) ended \(outcome), expected succeeded")
        }
        if o.filesAfterRequest2 == o.filesAfterRequest1 {
            reasons.append("request 2 changed no files, so the undo check proves nothing")
        }
        reasons += undoDifferences(expected: o.filesAfterRequest1, actual: o.filesAfterUndo)
        if let thread = o.persistedThread {
            if thread.requests.count != expectedRequests {
                reasons.append("thread.json records \(thread.requests.count) requests, expected \(expectedRequests)")
            }
            if !endsWithUndoNote(thread) { reasons.append("the undo note is missing from thread.json") }
        } else {
            reasons.append("thread.json could not be read back")
        }
        if let sent = o.secondRequestFirstSend {
            if !APIHistory.continues(o.threadMessagesAfterRequest1, in: sent) {
                reasons.append("request 2's first turn didn't carry request 1's earlier messages unchanged")
            }
        } else {
            reasons.append("request 2 never sent its first turn, so its earlier messages were not checked")
        }
        if o.launchCount != expectedLaunches {
            reasons.append("\(o.launchCount) launches recorded, expected \(expectedLaunches): request 1's run and final check, request 2's final check")
        }
        for count in o.launchCountsAtLaunchRequest {
            reasons.append("a launch was requested after its request ended (at \(count) launches): the final check already launched the app")
        }
        if let error = o.sessionLastError { reasons.append("the chat session reported: \(error)") }
        if let questions = o.questions { reasons += questionDifferences(questions, persisted: o.persistedThread) }
        if let runs = o.runs { reasons += runDifferences(runs, persisted: o.persistedThread) }
        reasons += networkDifferences(o.network, persisted: o.persistedThread)
        return (reasons.isEmpty, reasons)
    }

    /// The network checks; empty when the run scripted none (`network` nil).
    static func networkDifferences(_ n: NetworkObservation?, persisted: AgentThread?) -> [String] {
        guard let n else { return [] }
        guard let persisted else { return ["the network access couldn't be checked: thread.json could not be read back"] }
        var reasons: [String] = []
        let domain = n.expectedCard.domain
        if n.shownCard != n.expectedCard {
            reasons.append("the approval card showed \(n.shownCard.map { "\($0.domain) (\($0.reason))" } ?? "nothing"), expected \(domain)")
        }
        if n.allowedDomainsAfterRequest1 != [domain] {
            reasons.append("the project's approved list after request 1 is \(n.allowedDomainsAfterRequest1), expected [\(domain)]")
        }
        if !n.sourceAfterRequest1.contains(domain) {
            reasons.append("the code request 1 wrote doesn't reference \(domain)")
        }
        if n.guestAllowsLocalNetworking != true {
            reasons.append("the guest Info.plist doesn't set NSAllowsLocalNetworking (got \(n.guestAllowsLocalNetworking.map(String.init(describing:)) ?? "no plist"))")
        }
        let results = networkResults(in: persisted)
        guard results.count == 2 else {
            return reasons + ["thread.json holds \(results.count) network requests, expected 2"]
        }
        if !results[0].hasPrefix("approved") || results[0].contains("already") {
            reasons.append("the first network request wasn't answered by the user's approval (got \(results[0]))")
        }
        if !results[1].contains("already approved") {
            reasons.append("the repeated network request wasn't answered as already approved (got \(results[1]))")
        }
        let asked = persisted.requests.map { request in
            request.log.contains { if case .askedNetworkAccess = $0.kind { true } else { false } }
        }
        if asked != [true, false] {
            reasons.append("the approval card was shown for requests \(asked), expected only request 1 (the repeated request asked again)")
        }
        return reasons
    }

    /// The result text of every `request_network_access` call in the thread, in order.
    private static func networkResults(in thread: AgentThread) -> [String] {
        var found: [String] = []
        for (index, message) in thread.messages.enumerated() where message.role == .assistant {
            for case .toolUse(let id, RequestNetworkAccess.name, _, _) in message.content {
                guard index + 1 < thread.messages.count else { continue }
                for case .toolResult(let resultID, let text, _, _, _) in thread.messages[index + 1].content where resultID == id {
                    found.append(text)
                }
            }
        }
        return found
    }

    private static func runDifferences(_ r: RunObservation, persisted: AgentThread?) -> [String] {
        guard let persisted else { return ["the runs couldn't be checked: thread.json could not be read back"] }
        var reasons: [String] = []
        let expected: [[AgentAppRunSummary.Shape]] = [[.init(.crashed, false), .init(.running, true)], [.init(.running, true)]]
        for (index, want) in expected.enumerated() where persisted.requests.indices.contains(index) {
            let got = (persisted.requests[index].runs ?? []).map { AgentAppRunSummary.Shape($0.outcome, $0.isFinal) }
            if got != want {
                reasons.append("request \(index + 1) recorded runs \(got.map(\.description)), expected \(want.map(\.description))")
            }
        }
        let results = persisted.messages.flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(_, let text, false, _, _) = block, text.contains("crashed") { text } else { nil }
        }
        if !results.contains(where: { $0.contains("Fatal error") && $0.contains("booting") }) {
            reasons.append("no run tool_result told the model the app crashed with its Fatal error reason and its output (booting)")
        }
        if !r.crashRunHasOutputFile { reasons.append("the crashed run's folder has no guest-output.txt") }
        if r.crashRecordedInResult?.contains("SIGTRAP") != true {
            reasons.append("the crashed run's result.json has no launch.crash reason (got \(r.crashRecordedInResult ?? "none"))")
        }
        if r.appOpenAfterRequest != [true, true] {
            reasons.append("the app was open after requests \(r.appOpenAfterRequest), expected it open after both")
        }
        return reasons
    }

    private static func questionDifferences(_ q: QuestionObservation, persisted: AgentThread?) -> [String] {
        var reasons: [String] = []
        guard let persisted else { return ["the questions couldn't be checked: thread.json could not be read back"] }
        reasons += askResultDifferences(in: persisted, expected: q.expectedAnswers)
        reasons += summaryDifferences(in: persisted, expected: q.expectedAnswers, killed: q.threadAtKill)

        guard let killed = q.threadAtKill, let pending = killed.pendingRequest, pending.index == 1,
              killed.messages.last.flatMap(askID) != nil else {
            return reasons + ["the thread at the kill wasn't paused on request 2's ask (no pending record, or no trailing ask_user)"]
        }
        if !q.resumedFromPendingAsk { reasons.append("the relaunched chat didn't find the pending ask in the saved thread") }
        let answer = q.expectedAnswers.indices.contains(1) ? q.expectedAnswers[1] : []
        if !startsFromSavedThreadPlusAnswer(q.firstSendAfterResume, killed: killed, requestStart: pending.firstMessageIndex, answers: answer) {
            reasons.append("the resumed run's first turn wasn't the saved thread plus the answer to the ask")
        }
        return reasons
    }

    private static func askID(_ message: AgentMessage) -> String? {
        for case .toolUse(let id, AskUser.name, _, _) in message.content { return id }
        return nil
    }

    /// Every `ask_user` in the thread, in order, with its questions and the result text that answered it (nil if none).
    private static func asks(in thread: AgentThread) -> [(questions: [AgentQuestion], result: String?)] {
        var found: [(questions: [AgentQuestion], result: String?)] = []
        for (index, message) in thread.messages.enumerated() where message.role == .assistant {
            for case .toolUse(let id, AskUser.name, let input, _) in message.content {
                guard case .success(let questions) = AskUser.validate(input) else { continue }
                var result: String?
                if index + 1 < thread.messages.count {
                    for case .toolResult(let resultID, let text, false, _, _) in thread.messages[index + 1].content where resultID == id {
                        result = text
                    }
                }
                found.append((questions, result))
            }
        }
        return found
    }

    private static func askResultDifferences(in thread: AgentThread, expected: [[AgentAnswer]]) -> [String] {
        let found = asks(in: thread)
        guard found.count == expected.count else {
            return ["thread.json holds \(found.count) asks, expected \(expected.count)"]
        }
        var reasons: [String] = []
        for (index, ask) in found.enumerated() where ask.result != AskUser.result(for: ask.questions, answers: expected[index]) {
            reasons.append("ask \(index + 1) has no tool_result carrying the encoded answers")
        }
        return reasons
    }

    private static func summaryDifferences(in thread: AgentThread, expected: [[AgentAnswer]], killed: AgentThread?) -> [String] {
        var reasons: [String] = []
        if thread.requests.map(\.index) != Array(0..<expected.count) {
            reasons.append("thread.json requests are indexed \(thread.requests.map(\.index)), expected one summary per request: \(Array(0..<expected.count))")
        }
        for (index, request) in thread.requests.enumerated() where index < expected.count {
            let answers = expected[index]
            let round = QuestionRound(asked: answers.count, answered: answers.filter { !$0.youDecide }.count)
            if request.questions != [round] {
                reasons.append("request \(index + 1) records questions \(request.questions.map(String.init(describing:)) ?? "none"), expected [\(round)]")
            }
        }
        if thread.requests.indices.contains(1) {
            let turns = request(thread.requests[1], turnNumbers: ())
            if turns != Array(1...max(turns.count, 1)) || turns.isEmpty {
                reasons.append("request 2's turn numbers are \(turns), expected one unbroken count across the kill")
            }
            if let paused = killed?.pendingRequest, thread.requests[1].firstMessageIndex != paused.firstMessageIndex {
                reasons.append("request 2's first message index changed across the kill (\(paused.firstMessageIndex) to \(thread.requests[1].firstMessageIndex))")
            }
        }
        return reasons
    }

    private static func request(_ summary: AgentRequestSummary, turnNumbers: Void) -> [Int] {
        summary.log.compactMap { entry in
            if case .turnUsage(let turn, _, _) = entry.kind { turn } else { nil }
        }
    }

    /// The resumed request compacts with its own start, so earlier requests' thinking is left out of what it sends.
    private static func startsFromSavedThreadPlusAnswer(_ sent: [AgentMessage]?, killed: AgentThread, requestStart: Int,
                                                        answers: [AgentAnswer]) -> Bool {
        guard let sent, sent.count == killed.messages.count + 1,
              sent == APIHistory.compact(killed.messages + [sent[sent.count - 1]], requestStart: requestStart),
              let last = sent.last, last.role == .user, let ask = killed.messages.last,
              case .toolUse(let id, _, let input, _)? = ask.content.first(where: { askID(AgentMessage(role: .assistant, content: [$0])) != nil }),
              case .success(let questions) = AskUser.validate(input) else { return false }
        return last.content == [.toolResult(toolUseID: id, text: AskUser.result(for: questions, answers: answers), isError: false)]
    }

    private static func undoDifferences(expected: FileState, actual: FileState) -> [String] {
        var reasons: [String] = []
        if expected.order != actual.order {
            reasons.append("after undo the file order is \(actual.order), expected \(expected.order)")
        }
        let names = Set(expected.hashes.keys).union(actual.hashes.keys).sorted()
        let differing = names.filter { expected.hashes[$0] != actual.hashes[$0] }
        if !differing.isEmpty {
            reasons.append("after undo these files differ from request 1's result: \(differing.joined(separator: ", "))")
        }
        return reasons
    }

    private static func endsWithUndoNote(_ thread: AgentThread) -> Bool {
        thread.messages.last?.content.contains(.text(AgentChat.undoNote)) == true
    }
}
