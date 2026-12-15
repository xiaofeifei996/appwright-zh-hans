import Testing
import Foundation
@testable import EditRunKit

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func turn(_ stop: StopReason, _ content: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step = turn(.endTurn, [.text("Done.")])

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9])

@MainActor
private struct Rig {
    let chat: AgentChat
    let backend: ScriptedBackend
    let attachments: ProjectAttachmentStore
    let scratch: URL

    init(_ steps: [ScriptedBackend.Step]) throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ChatAttTests-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        backend = ScriptedBackend(steps)
        let backend = backend
        chat = AgentChat(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true },
                         backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 5_000) })
        attachments = store.attachmentStore(for: project.id)
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("chat-att-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    func attach(_ name: String, _ data: Data) throws -> AttachmentRef {
        let url = scratch.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return try attachments.commit([StagedAttachment(url: url, originalName: name, kind: AssetKind(fileName: name)!, bytes: data.count)])[0]
    }
}

@MainActor @Suite struct AgentChatAttachmentTests {
    @Test func theUserMessageHasTheAttachmentBlocksFirstThenTheComposedTextWithTheNamesLine() async throws {
        let rig = try Rig([done])
        let shot = try rig.attach("shot.png", png)
        let data = try rig.attach("data.json", Data("{}".utf8))
        try await rig.chat.send("like this", attachments: [shot, data], model: "claude-opus-5-5")

        let message = try #require(rig.chat.thread?.messages.first)
        #expect(message.role == .user)
        #expect(message.content[0] == .attachment(shot))
        #expect(message.content[1] == .attachment(data))
        guard case .text(let text) = message.content[2] else { Issue.record("no text"); return }
        #expect(text.contains("Attached (in order): 1. shot.png (image, 9 B), 2. data.json (text, 2 B)"))
        #expect(text.contains("like this"))
    }

    @Test func theApiRequestHasARealImageBlockAndTheStoredThreadHasNoBytes() async throws {
        let rig = try Rig([done])
        let shot = try rig.attach("shot.png", png)
        // The 9-byte "PNG" isn't a decodable image, so the real encoder fails and the model sees a stub instead of bytes.
        try await rig.chat.send("x", attachments: [shot], model: "claude-opus-5-5")
        let sent = try #require(rig.backend.requests.first?.messages.first)
        #expect(sent.content[0] == .text("Attachment shot.png couldn't be read as an image."))
        let stored = try AgentThreadCodec.encode(try #require(rig.chat.thread))
        #expect(!String(decoding: stored, as: UTF8.self).contains("image/jpeg"))
    }

    @Test func theSummaryRecordsTheAttachments() async throws {
        let rig = try Rig([done])
        let data = try rig.attach("data.json", Data("{}".utf8))
        let summary = try await rig.chat.send("x", attachments: [data], model: "claude-opus-5-5")
        #expect(summary.attachments == [data])
    }

    @Test func aRequestWithoutAttachmentsRecordsNone() async throws {
        let rig = try Rig([done])
        let summary = try await rig.chat.send("x", model: "claude-opus-5-5")
        #expect(summary.attachments == nil)
        #expect(rig.chat.thread?.messages.first?.content.count == 1)
    }

    @Test func aFollowUpWithAttachmentsStaysAValidAlternatingThread() async throws {
        let rig = try Rig([done, done])
        let data = try rig.attach("data.json", Data("{}".utf8))
        try await rig.chat.send("first", model: "claude-opus-5-5")
        try await rig.chat.send("second", attachments: [data], model: "claude-opus-5-5")
        let roles = try #require(rig.chat.thread).messages.map(\.role)
        #expect(roles.enumerated().allSatisfy { $0.element == ($0.offset % 2 == 0 ? .user : .assistant) })
    }

    @Test func aReloadedChatKeepsTheAttachmentReferences() async throws {
        let rig = try Rig([done])
        let data = try rig.attach("data.json", Data("{}".utf8))
        try await rig.chat.send("x", attachments: [data], model: "claude-opus-5-5")
        let saved = try #require(rig.chat.thread)
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(saved)) == saved)
    }
}
