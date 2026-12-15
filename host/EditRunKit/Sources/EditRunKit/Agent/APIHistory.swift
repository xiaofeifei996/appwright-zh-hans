import Foundation

/// The thread as the API gets it, before attachment and screenshot references are expanded. A pure function of the
/// stored messages: `AgentRunner.messages` keeps everything, and the same input always gives the same output, so a
/// request's cached prefix stays byte-identical from turn to turn.
enum APIHistory {
    /// Earlier requests (before `requestStart`) lose their thinking blocks, page text, attachment images, stale
    /// screenshots and file bodies. Once the context guard has fired, the messages before `guardBoundary` are also
    /// trimmed of superseded file bodies and thinking (`ContextGuardTrimmer`).
    static func compact(_ messages: [AgentMessage], requestStart: Int, guardBoundary: Int? = nil) -> [AgentMessage] {
        let stripped = ThinkingHistoryStripper.strip(messages, before: requestStart)
        let web = WebHistoryCompactor.compact(stripped, before: requestStart)
        let attachments = AttachmentHistoryCompactor.compact(web, before: requestStart)
        let screenshots = ScreenshotHistoryCompactor.compact(attachments, before: requestStart)
        let files = FileHistoryCompactor.compact(screenshots, before: requestStart)
        return guardBoundary.map { ContextGuardTrimmer.trim(files, through: $0) } ?? files
    }

    /// True when `sent` is what a request starting after `history` sends: the history as `compact` leaves it, then at
    /// least one new message. The e2e verdicts use it to check that a later request carried the earlier ones unchanged.
    static func continues(_ history: [AgentMessage], in sent: [AgentMessage]) -> Bool {
        guard sent.count > history.count else { return false }
        return sent == compact(history + sent.dropFirst(history.count), requestStart: history.count)
    }
}
