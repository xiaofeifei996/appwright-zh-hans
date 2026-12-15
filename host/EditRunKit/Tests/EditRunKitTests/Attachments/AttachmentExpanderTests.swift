import Testing
import Foundation
@testable import EditRunKit

@Suite struct AttachmentExpanderTests {
    private let root: URL
    private let store: ProjectAttachmentStore
    private let encoder = FakeImageReencoder()
    private let expander: AttachmentExpander

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("expand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"))
        expander = AttachmentExpander(store: store, reencoder: encoder)
    }

    @discardableResult
    private func put(_ name: String, _ data: Data) throws -> AttachmentRef {
        let src = root.appendingPathComponent("src-\(UUID().uuidString)")
        try data.write(to: src)
        let staged = StagedAttachment(url: src, originalName: name, kind: try #require(AssetKind(fileName: name)), bytes: data.count)
        return try store.commit([staged])[0]
    }

    private func user(_ blocks: [ContentBlock]) -> [AgentMessage] { [AgentMessage(role: .user, content: blocks)] }

    private func expand(_ blocks: [ContentBlock]) async -> [ContentBlock] {
        await expander.expand(user(blocks))[0].content
    }

    private static let jpegBase64 = Data("JPEG".utf8).base64EncodedString()

    @Test func anImageBecomesAnImageBlockWithBase64JPEG() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
        let out = await expand([.attachment(ref), .text("look")])
        guard case .opaque(let block) = out[0] else { Issue.record("not opaque: \(out[0])"); return }
        #expect(block.serialized() == #"{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"\#(Self.jpegBase64)"}}"#)
        #expect(out[1] == .text("look"))
    }

    @Test func withoutImageSupportAnImageBecomesANote() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
        let out = await expander.expand(user([.attachment(ref), .text("look")]), supportsImages: false)[0].content
        guard case .text(let note) = out[0] else { Issue.record("not text: \(out[0])"); return }
        #expect(note.contains(AttachmentExpander.noImageNote))
        #expect(note.contains("shot.png"))
        #expect(out[1] == .text("look"))
    }

    @Test func withoutImageSupportAViewedImageResultSaysNoImageWasAttached() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
        let result = ContentBlock.toolResult(toolUseID: "t1", text: "Viewing shot.png", isError: false, attachment: ref)
        let out = await expander.expand(user([result]), supportsImages: false)[0].content
        guard case .toolResult("t1", let text, false, nil, _) = out[0] else { Issue.record("shape: \(out[0])"); return }
        #expect(text.hasPrefix("Viewing shot.png"))
        #expect(text.contains(AttachmentExpander.noImageNote))
    }

    @Test func aTextFileBecomesATextBlockWithItsContent() async throws {
        let ref = try put("data.json", Data(#"{"a":1}"#.utf8))
        let out = await expand([.attachment(ref)])
        #expect(out == [.text("Attachment data.json (text, 7 B):\n{\"a\":1}")])
    }

    @Test func aLongTextFileIsCutAtSixteenKilobytesWithANote() async throws {
        let big = Data(String(repeating: "x", count: 40 << 10).utf8)
        let ref = try put("big.txt", big)
        guard case .text(let text) = await expand([.attachment(ref)])[0] else { Issue.record("not text"); return }
        #expect(text.hasSuffix("\n[Truncated: showing 16 KB of 40 KB]"))
        #expect(text.utf8.count < (16 << 10) + 200)
    }

    @Test func otherKindsBecomeOneLineOfText() async throws {
        let ref = try put("clip.mp4", Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]))
        let out = await expand([.attachment(ref)])
        #expect(out == [.text("Attachment clip.mp4 (video, 12 B). You can't see inside it; add_to_app can copy it into the app.")])
    }

    @Test func aMissingFileGetsAStubInItsPlace() async {
        let ref = AttachmentRef(name: "logo.png", kind: .image, bytes: 5)
        #expect(await expand([.attachment(ref)]) == [.text("Attachment logo.png is no longer available.")])
        #expect(encoder.calls == 0)
    }

    @Test func anUndecodableImageGetsAStub() async throws {
        let ref = try put("bad.png", Data([0x89, 0x50, 0x4E, 0x47, 9]))
        encoder.failing = true
        #expect(await expand([.attachment(ref)]) == [.text("Attachment bad.png couldn't be read as an image.")])
    }

    @Test func twoExpandsEncodeOnce() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1]))
        _ = await expand([.attachment(ref)])
        _ = await expand([.attachment(ref), .text("again")])
        #expect(encoder.calls == 1)
    }

    @Test func anImageToolResultBecomesATextAndImageToolResult() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1]))
        let out = await expand([.toolResult(toolUseID: "toolu_1", text: "shot.png (image, 5 B)", isError: false, attachment: ref)])
        guard case .opaque(let block) = out[0] else { Issue.record("not opaque"); return }
        #expect(block.serialized() == #"{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text","text":"shot.png (image, 5 B)"},{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"\#(Self.jpegBase64)"}}],"is_error":false}"#)
    }

    @Test func aToolResultWhoseImageIsGoneFallsBackToPlainText() async {
        let ref = AttachmentRef(name: "gone.png", kind: .image, bytes: 5)
        let out = await expand([.toolResult(toolUseID: "t", text: "gone.png (image, 5 B)", isError: false, attachment: ref)])
        #expect(out == [.toolResult(toolUseID: "t", text: "gone.png (image, 5 B)\nAttachment gone.png is no longer available.",
                                    isError: false)])
    }

    @Test func blocksWithoutAttachmentsPassThroughUntouched() async {
        let blocks: [ContentBlock] = [.toolResult(toolUseID: "t", text: "ok", isError: true), .text("hi")]
        #expect(await expand(blocks) == blocks)
    }

    @Test func theStoredMessagesAreNotChanged() async throws {
        let ref = try put("shot.png", Data([0x89, 0x50, 0x4E, 0x47, 1]))
        let original = user([.attachment(ref)])
        _ = await expander.expand(original)
        #expect(original == user([.attachment(ref)]))
    }
}
