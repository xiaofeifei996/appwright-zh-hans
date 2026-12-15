import Testing
import Foundation
@testable import EditRunKit

private final class FakeBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func view(_ id: String, _ name: String = "shot.png") -> ContentBlock { call(id, "view_attachment", #"{"name":"\#(name)"}"#) }
private func add(_ id: String, _ name: String = "data.json", as asset: String? = nil) -> ContentBlock {
    call(id, "add_to_app", asset.map { #"{"attachment":"\#(name)","as":"\#($0)"}"# } ?? #"{"attachment":"\#(name)"}"#)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

private let attachmentPNGBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

@MainActor
private struct Rig {
    let runner: AgentRunner
    let backend: ScriptedBackend
    let shot: AttachmentRef
    let data: AttachmentRef
    let assets: ProjectAssetStore
    let encoder: FakeImageReencoder

    init(_ steps: [ScriptedBackend.Step], requestStart: Int = 0, caps: AgentRunner.Caps = .init()) throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("AttRunTests-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let attachments = store.attachmentStore(for: project.id)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("att-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        func put(_ name: String, _ bytes: Data) throws -> AttachmentRef {
            let url = scratch.appendingPathComponent(name)
            try bytes.write(to: url)
            return try attachments.commit([StagedAttachment(url: url, originalName: name, kind: AssetKind(fileName: name)!, bytes: bytes.count)])[0]
        }
        shot = try put("shot.png", attachmentPNGBytes)
        data = try put("data.json", Data(#"{"a":1}"#.utf8))
        assets = store.assetStore(for: project.id)
        encoder = FakeImageReencoder()
        backend = ScriptedBackend(steps)
        runner = AgentRunner(backend: backend,
                             executor: ProjectToolExecutor(store: store, projectID: project.id, builder: FakeBuilder(), isKnownSymbol: { _ in true }),
                             model: .opus, caps: caps, requestStart: requestStart,
                             attachments: AttachmentExpander(store: attachments, reencoder: encoder))
    }

    var firstMessage: AgentMessage { AgentMessage(role: .user, content: [.attachment(shot), .attachment(data), .text("go")]) }
}

private func results(_ message: AgentMessage?) -> [(id: String, text: String, isError: Bool)] {
    (message?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, text, isError) } else { nil }
    }
}

private func isImageBlock(_ block: ContentBlock) -> Bool {
    if case .opaque(let value) = block, value["type"]?.stringValue == "image" { true } else { false }
}

@MainActor @Suite struct AgentRunnerAttachmentTests {
    @Test func theRequestCarriesTheAttachmentsAsRealBlocksWhileTheThreadKeepsReferences() async throws {
        let rig = try Rig([done])
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        let sent = try #require(rig.backend.requests.first?.messages.first)
        #expect(isImageBlock(sent.content[0]))
        #expect(sent.content[1] == .text("Attachment data.json (text, 7 B):\n{\"a\":1}"))
        #expect(rig.runner.messages.first?.content.first == .attachment(rig.shot))
    }

    @Test func aViewedImageComesBackAsAnImageToolResultAndIsLogged() async throws {
        let rig = try Rig([tools(view("v1")), done])
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        let sentResult = try #require(rig.backend.requests[1].messages.last?.content.first)
        guard case .opaque(let value) = sentResult else { Issue.record("not opaque: \(sentResult)"); return }
        #expect(value["type"]?.stringValue == "tool_result")
        #expect(value.serialized().contains(#""type":"image""#))
        #expect(rig.runner.messages[2].content.first == .toolResult(
            toolUseID: "v1", text: "shot.png (image, 11 B, shown as JPEG)", isError: false, attachment: rig.shot))
        #expect(rig.runner.log.contains { $0.kind == .viewedAttachment(name: "shot.png") })
        #expect(rig.runner.attachmentViews == 1)
    }

    @Test func laterRequestsGetAStubInPlaceOfEarlierImagesButTheThreadKeepsThem() async throws {
        // Request 1 is messages 0...1; request 2 starts at index 2.
        let rig = try Rig([done], requestStart: 2)
        let earlier = [rig.firstMessage, AgentMessage(role: .assistant, content: [.text("ok")]),
                       AgentMessage(role: .user, content: [.attachment(rig.shot), .text("second")])]
        await rig.runner.run(messages: earlier, prompt: "second")
        let sent = try #require(rig.backend.requests.first?.messages)
        #expect(sent[0].content[0] == .text("[Image shot.png attached earlier; call view_attachment to see it again.]"))
        #expect(isImageBlock(sent[2].content[0]), "the current request keeps its image")
        #expect(rig.runner.messages[0].content[0] == .attachment(rig.shot))
        #expect(rig.encoder.calls == 1, "only the current image was encoded")
    }

    @Test func theEleventhViewGetsTheCapMessage() async throws {
        let steps = (1...11).map { tools(view("v\($0)")) } + [done]
        let rig = try Rig(steps)
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        let eleventh = try #require(results(rig.backend.requests[11].messages.last).first)
        #expect(eleventh.isError)
        #expect(eleventh.text == AgentRunner.attachmentViewCapReached(10))
        #expect(rig.runner.attachmentViews == 10)
    }

    @Test func theEleventhAddToAppGetsTheCapMessageAndFailedCallsCount() async throws {
        let steps = (1...11).map { tools(add("a\($0)", "missing\($0).json")) } + [done]
        let rig = try Rig(steps)
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        let first = try #require(results(rig.backend.requests[1].messages.last).first)
        #expect(first.isError, "a missing attachment fails but still counts")
        let eleventh = try #require(results(rig.backend.requests[11].messages.last).first)
        #expect(eleventh.text == AgentRunner.addToAppCapReached(10))
        #expect(rig.runner.addedToApp == 10)
    }

    @Test func addingToTheAppCopiesTheFileAndLogsIt() async throws {
        let rig = try Rig([tools(add("a1", as: "deck.json")), done])
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        #expect(rig.assets.list().map(\.name) == ["deck.json"])
        #expect(rig.runner.log.contains { $0.kind == .addedToApp(attachment: "data.json", asset: "deck.json", bytes: 7) })
        let nudge = rig.backend.requests.last?.messages.last?.content
        #expect(nudge == [.text(AgentRunner.nudge)], "a copied asset means the app must be rebuilt before finishing")
    }

    @Test func theRecordListsTheAttachmentsAndWhatWasAddedToTheApp() async throws {
        let rig = try Rig([tools(add("a1", as: "deck.json")), done])
        await rig.runner.run(messages: [rig.firstMessage], prompt: "go")
        let record = rig.runner.makeRecord()
        #expect(record.attachments == [rig.shot, rig.data])
        #expect(record.addedToApp == [AddedToAppRecord(attachment: "data.json", asset: "deck.json")])
    }

    @Test func theCountsSurviveAResume() async throws {
        let first = try Rig([tools(view("v1")), tools(add("a1")), done])
        await first.runner.run(messages: [first.firstMessage], prompt: "go")
        let progress = first.runner.progress
        #expect(progress.attachmentViews == 1 && progress.addedToApp == 1)

        let caps = AgentRunner.Caps(maxAttachmentViews: 1)
        let second = try Rig([tools(view("v2")), done], caps: caps)
        await second.runner.run(resuming: [second.firstMessage], progress: progress, prompt: "go")
        let result = try #require(results(second.backend.requests[1].messages.last).first)
        #expect(result.text == AgentRunner.attachmentViewCapReached(1))
    }

    @Test func progressSavedBeforeAttachmentsExistedDecodesWithZeroCounts() throws {
        let json = try JSONEncoder().encode(AgentRunner.Progress())
        var object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        object.removeValue(forKey: "attachmentViews")
        object.removeValue(forKey: "addedToApp")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(AgentRunner.Progress.self, from: old)
        #expect(decoded.attachmentViews == 0 && decoded.addedToApp == 0)
    }

    @Test func aPartialResultKeepsItsImageReference() throws {
        let partial = AgentPartialResult(toolUseID: "v1", text: "shot.png", isError: false,
                                         attachment: AttachmentRef(name: "shot.png", kind: .image, bytes: 1))
        let decoded = try JSONDecoder().decode(AgentPartialResult.self, from: JSONEncoder().encode(partial))
        #expect(decoded == partial)
        let old = try JSONDecoder().decode(AgentPartialResult.self, from: Data(#"{"toolUseID":"a","text":"t","isError":false}"#.utf8))
        #expect(old.attachment == nil)
    }
}
