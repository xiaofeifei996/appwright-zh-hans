import Foundation

/// Where the host keeps the JPEG of a screenshot.
public protocol ScreenshotStore: Sendable {
    /// The stored `shot.jpg`, or nil when it's gone.
    func read(_ ref: ScreenshotRef) -> Data?
}

/// Turns the screenshot references in a thread into what the API reads: the run's text, then each image after its
/// `Screen (…)` summary (when it has one), in one `tool_result`. It works on the copy sent to the API, so the stored thread keeps only references.
///
/// The stored JPEG goes out as it is, never re-encoded, so the same bytes (and the same prompt-cache prefix) are sent
/// every time the thread is.
public struct ScreenshotExpander: Sendable {
    private let store: any ScreenshotStore
    public init(store: any ScreenshotStore) { self.store = store }

    /// Said in a run result in place of its screenshots, to a model that can't take images.
    public static let noImageNote = "No screenshot was attached: this model can't view images."

    /// `supportsImages` false: the result keeps its text and screen summaries and says no image was attached.
    public func expand(_ messages: [AgentMessage], supportsImages: Bool = true) -> [AgentMessage] {
        messages.map { message in
            guard message.content.contains(where: Self.hasScreenshot) else { return message }
            return AgentMessage(role: message.role,
                                content: message.content.map { supportsImages ? expand($0) : described($0) })
        }
    }

    private func described(_ block: ContentBlock) -> ContentBlock {
        guard case .toolResult(let id, let text, let isError, _, let refs) = block, !refs.isEmpty else { return block }
        let screens = refs.compactMap(\.screen)
        return .toolResult(toolUseID: id, text: ([text] + screens + [Self.noImageNote]).joined(separator: "\n"), isError: isError)
    }

    private static func hasScreenshot(_ block: ContentBlock) -> Bool {
        if case .toolResult(_, _, _, _, let refs) = block { !refs.isEmpty } else { false }
    }

    private func expand(_ block: ContentBlock) -> ContentBlock {
        guard case .toolResult(let id, let text, let isError, _, let refs) = block, !refs.isEmpty else { return block }
        let found = refs.map { ref in (ref, store.read(ref)) }
        let missing = found.filter { $0.1 == nil }.map { Self.missing($0.0) }
        let fullText = ([text] + missing).joined(separator: "\n")
        guard missing.count < refs.count else { return .toolResult(toolUseID: id, text: fullText, isError: isError) }
        var parts: [JSONValue] = [Self.textBlock(fullText)]
        for case let (ref, jpeg?) in found {
            if let screen = ref.screen { parts.append(Self.textBlock(screen)) }
            parts.append(.object(["type": .string("image"),
                                  "source": .object(["type": .string("base64"), "media_type": .string("image/jpeg"),
                                                     "data": .string(jpeg.base64EncodedString())])]))
        }
        return .opaque(.object(["type": .string("tool_result"), "tool_use_id": .string(id),
                                "content": .array(parts), "is_error": .bool(isError)]))
    }

    private static func textBlock(_ text: String) -> JSONValue { .object(["type": .string("text"), "text": .string(text)]) }
    static func missing(_ ref: ScreenshotRef) -> String { "Screenshot from \(ref.run) is no longer available." }
}
