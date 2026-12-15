import Foundation

/// Replaces stale screenshots with a one-line stub in the messages sent to the API. Every build makes an earlier
/// picture of the app wrong, so a screenshot from an earlier request never stays, and within the current request only
/// the last few do (counted per image: a P-11 `run` result can carry several). The `Screen (…)` summary goes with the
/// image, as it is just as stale. A pure function of its input: the stored thread keeps the references, and
/// compacting twice gives the same messages.
enum ScreenshotHistoryCompactor {
    static let stub = "[Screenshot from an earlier run; run again with screenshot: true to see the current screen.]"
    /// Screenshots the current request keeps in the API copy.
    static let keepLastDefault = 3

    static func compact(_ messages: [AgentMessage], before requestStart: Int, keepLast: Int = keepLastDefault) -> [AgentMessage] {
        // Rank every ref in order; a ref is kept only in the current request and among its last `keepLast`.
        var refPositions: [(message: Int, block: Int, ref: Int)] = []
        for (m, message) in messages.enumerated() {
            for (b, block) in message.content.enumerated() {
                if case .toolResult(_, _, _, _, let refs) = block { refPositions += refs.indices.map { (m, b, $0) } }
            }
        }
        guard !refPositions.isEmpty else { return messages }
        let current = refPositions.filter { $0.message >= requestStart }
        let keptCurrent = Set(current.suffix(max(keepLast, 0)).map { "\($0.message).\($0.block).\($0.ref)" })

        return messages.enumerated().map { m, message in
            guard message.content.contains(where: { if case .toolResult(_, _, _, _, let s) = $0 { !s.isEmpty } else { false } })
            else { return message }
            let content = message.content.enumerated().map { b, block -> ContentBlock in
                guard case .toolResult(let id, let text, let isError, let attachment, let refs) = block, !refs.isEmpty else { return block }
                let kept = refs.indices.filter { m >= requestStart && keptCurrent.contains("\(m).\(b).\($0)") }.map { refs[$0] }
                if kept.count == refs.count { return block }
                return .toolResult(toolUseID: id, text: text + "\n" + stub, isError: isError, attachment: attachment, screenshots: kept)
            }
            return AgentMessage(role: message.role, content: content)
        }
    }
}
