import Foundation

/// Turns the attachment references in a thread into what the API reads: image blocks, text blocks, or a one-line
/// stub. It works on the copy sent to the API, so the stored thread keeps only references.
///
/// Encoding an image takes real CPU and a second encode could change the bytes (and so the prompt cache), so each
/// image is encoded once per expander, keyed by its name, size and modification time.
public actor AttachmentExpander {
    private struct Key: Hashable { let name: String; let bytes: Int; let modified: Date }

    private let store: ProjectAttachmentStore
    private let reencoder: any ImageReencoding
    private var encoded: [Key: Result<EncodedImage, ImageReencodingError>] = [:]

    public init(store: ProjectAttachmentStore, reencoder: any ImageReencoding = ImageIOReencoder()) {
        self.store = store
        self.reencoder = reencoder
    }

    /// Said in place of an image to a model that can't take images.
    public static let noImageNote = "[image not attached: this model can't view images]"

    /// `supportsImages` false (a model without image input): images become a note, and nothing is encoded.
    public func expand(_ messages: [AgentMessage], supportsImages: Bool = true) -> [AgentMessage] {
        messages.map { message in
            guard message.content.contains(where: Self.needsExpansion) else { return message }
            return AgentMessage(role: message.role, content: message.content.map { expand($0, supportsImages: supportsImages) })
        }
    }

    private static func needsExpansion(_ block: ContentBlock) -> Bool {
        switch block {
        case .attachment: true
        case .toolResult(_, _, _, let attachment, _): attachment != nil
        default: false
        }
    }

    private func expand(_ block: ContentBlock, supportsImages: Bool) -> ContentBlock {
        switch block {
        case .attachment(let ref) where ref.kind == .image && !supportsImages:
            guard store.url(for: ref.name) != nil else { return .text(Self.missing(ref)) }
            return .text("\(Self.noImageNote) Attachment \(ref.name) (\(ref.kind.rawValue), \(AssetSize.label(ref.bytes)))")
        case .attachment(let ref): return expand(ref)
        case .toolResult(let id, let text, let isError, _?, _) where !supportsImages:
            return .toolResult(toolUseID: id, text: text + "\n" + Self.noImageNote, isError: isError)
        case .toolResult(let id, let text, let isError, let ref?, _): return expandResult(id: id, text: text, isError: isError, ref: ref)
        default: return block
        }
    }

    // MARK: Message attachments

    private func expand(_ ref: AttachmentRef) -> ContentBlock {
        guard store.url(for: ref.name) != nil else { return .text(Self.missing(ref)) }
        let header = "Attachment \(ref.name) (\(ref.kind.rawValue), \(AssetSize.label(ref.bytes)))"
        switch ref.kind {
        case .image:
            switch image(ref) {
            case .success(let jpeg): return .opaque(Self.imageBlock(jpeg))
            case .failure: return .text("Attachment \(ref.name) couldn't be read as an image.")
            }
        case .text:
            guard let data = try? store.read(name: ref.name, limit: AttachmentLimits.textBlockBytes),
                  let text = TextSlice.text(from: data, totalBytes: ref.bytes, limit: AttachmentLimits.textBlockBytes) else {
                return .text("Attachment \(ref.name) couldn't be read as text.")
            }
            return .text("\(header):\n\(text)")
        case .audio, .video, .font, .pdf, .model:
            return .text("\(header). You can't see inside it; add_to_app can copy it into the app.")
        }
    }

    // MARK: view_attachment results

    private func expandResult(id: String, text: String, isError: Bool, ref: AttachmentRef) -> ContentBlock {
        guard store.url(for: ref.name) != nil else {
            return .toolResult(toolUseID: id, text: text + "\n" + Self.missing(ref), isError: isError)
        }
        switch image(ref) {
        case .failure:
            return .toolResult(toolUseID: id, text: text + "\nAttachment \(ref.name) couldn't be read as an image.", isError: isError)
        case .success(let jpeg):
            return .opaque(.object([
                "type": .string("tool_result"), "tool_use_id": .string(id),
                "content": .array([.object(["type": .string("text"), "text": .string(text)]), Self.imageBlock(jpeg)]),
                "is_error": .bool(isError),
            ]))
        }
    }

    // MARK: Images

    private func image(_ ref: AttachmentRef) -> Result<EncodedImage, ImageReencodingError> {
        let modified = store.url(for: ref.name)
            .flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date } ?? .distantPast
        let key = Key(name: ref.name, bytes: ref.bytes, modified: modified)
        if let known = encoded[key] { return known }
        let result: Result<EncodedImage, ImageReencodingError>
        if let data = try? store.read(name: ref.name, limit: AttachmentLimits.fileBytes) {
            do { result = .success(try reencoder.jpeg(data)) } catch { result = .failure(error as? ImageReencodingError ?? .undecodable) }
        } else {
            result = .failure(.undecodable)
        }
        encoded[key] = result
        return result
    }

    private static func imageBlock(_ image: EncodedImage) -> JSONValue {
        .object(["type": .string("image"),
                 "source": .object(["type": .string("base64"), "media_type": .string("image/jpeg"),
                                    "data": .string(image.data.base64EncodedString())])])
    }

    private static func missing(_ ref: AttachmentRef) -> String { "Attachment \(ref.name) is no longer available." }
}
