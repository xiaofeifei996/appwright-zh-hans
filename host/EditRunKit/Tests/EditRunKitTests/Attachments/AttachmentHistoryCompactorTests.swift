import Testing
@testable import EditRunKit

@Suite struct AttachmentHistoryCompactorTests {
    private let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 10)
    private let data = AttachmentRef(name: "data.json", kind: .text, bytes: 10)
    private let clip = AttachmentRef(name: "clip.mp4", kind: .video, bytes: 10)

    private func stub(_ name: String) -> String { "[Image \(name) attached earlier; call view_attachment to see it again.]" }

    /// Request 1 (indices 0...3) attaches three files and views one; request 2 starts at index 4.
    private func thread() -> [AgentMessage] {
        [
            AgentMessage(role: .user, content: [.attachment(shot), .attachment(data), .attachment(clip), .text("first")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "v1", name: "view_attachment", input: nil, rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "v1", text: "shot.png (image, 10 B)", isError: false, attachment: shot)]),
            AgentMessage(role: .assistant, content: [.text("done")]),
            AgentMessage(role: .user, content: [.attachment(shot), .text("second")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "v2", name: "view_attachment", input: nil, rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "v2", text: "shot.png (image, 10 B)", isError: false, attachment: shot)]),
        ]
    }

    @Test func onlyEarlierRequestsImagesAreStubbed() {
        let original = thread()
        let out = AttachmentHistoryCompactor.compact(original, before: 4)
        #expect(out[0].content[0] == .text(stub("shot.png")))
        #expect(out[2].content == [.toolResult(toolUseID: "v1", text: "shot.png (image, 10 B)\n" + stub("shot.png"), isError: false)])
        #expect(out[4] == original[4], "the current request keeps its image")
        #expect(out[6] == original[6])
    }

    @Test func textAndOtherKindsAreLeftAlone() {
        let out = AttachmentHistoryCompactor.compact(thread(), before: 4)
        #expect(out[0].content[1] == .attachment(data))
        #expect(out[0].content[2] == .attachment(clip))
        #expect(out[0].content[3] == .text("first"))
    }

    @Test func runningItTwiceGivesTheSameOutput() {
        let once = AttachmentHistoryCompactor.compact(thread(), before: 4)
        #expect(AttachmentHistoryCompactor.compact(once, before: 4) == once)
    }

    @Test func theFirstRequestIsNeverStubbed() {
        let original = thread()
        #expect(AttachmentHistoryCompactor.compact(original, before: 0) == original)
    }

    @Test func aThreadWithoutAttachmentsComesBackUnchanged() {
        let plain = [AgentMessage(role: .user, content: [.text("hi")]),
                     AgentMessage(role: .assistant, content: [.text("hello")]),
                     AgentMessage(role: .user, content: [.text("again")])]
        #expect(AttachmentHistoryCompactor.compact(plain, before: 2) == plain)
    }
}
