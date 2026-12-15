import Foundation

/// Replaces the page text and search results of earlier requests with one-line stubs in the messages sent to the API,
/// so a long chat doesn't pay for every page it ever read. Only results before the current request are touched, which
/// keeps the prompt-cache prefix stable while a request runs. A pure function of its input: the stored thread keeps
/// the full text, and compacting twice gives the same messages.
enum WebHistoryCompactor {
    static func compact(_ messages: [AgentMessage], before requestStart: Int) -> [AgentMessage] {
        guard requestStart > 0, !messages.isEmpty else { return messages }
        var calls: [String: (name: String, input: JSONValue?)] = [:]
        var result = messages
        for index in messages.indices {
            if index >= requestStart { break }
            let message = messages[index]
            for case .toolUse(let id, let name, let input, _) in message.content { calls[id] = (name, input) }
            guard message.role == .user else { continue }
            let content = message.content.map { block -> ContentBlock in
                guard case .toolResult(let id, let text, false, _, _) = block, let call = calls[id], !isStub(text) else { return block }
                guard let stub = stub(for: call.name, input: call.input, text: text) else { return block }
                return .toolResult(toolUseID: id, text: stub, isError: false)
            }
            result[index] = AgentMessage(role: message.role, content: content)
        }
        return result
    }

    private static let stubSuffix = "again if needed.]"

    private static func isStub(_ text: String) -> Bool { text.hasPrefix("[") && text.hasSuffix(stubSuffix) }

    private static func stub(for tool: String, input: JSONValue?, text: String) -> String? {
        switch tool {
        case AgentTools.readPageName:
            guard let url = input?["url"]?.stringValue else { return nil }
            let title = PageSlicer.capped(pageTitle(from: text) ?? URL(string: url)?.host ?? url, bytes: PageSlicer.maxTitleBytes)
            return "[Read \(title) (\(PageSlicer.capped(url, bytes: PageSlicer.maxURLBytes))) earlier; call read_page \(stubSuffix)"
        case AgentTools.webSearchName:
            guard let query = input?["query"]?.stringValue else { return nil }
            return "[Searched the web for \"\(query)\" earlier; search \(stubSuffix)"
        default: return nil
        }
    }

    /// The title from the `# <title> — <url>` line every read_page result starts with.
    private static func pageTitle(from text: String) -> String? {
        guard text.hasPrefix("# ") else { return nil }
        let line = text.dropFirst(2).prefix { $0 != "\n" }
        guard let separator = line.range(of: " — ", options: .backwards) else { return nil }
        let title = line[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }
}
