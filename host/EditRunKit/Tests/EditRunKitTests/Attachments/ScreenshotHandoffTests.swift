import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import EditRunKit

@MainActor
@Suite struct ScreenshotHandoffTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString)")

    private func png() throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0.2, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private var currentThread: AgentThread {
        var thread = AgentThread.new(model: "m")
        thread.prefix = AgentPrefix.current
        return thread
    }

    private var preAttachmentThread: AgentThread {
        var thread = AgentThread.new(model: "m")
        thread.prefix = AgentPrefix(system: "s", tools: AgentTools.specs.filter { $0.name != "add_to_app" && $0.name != "view_attachment" })
        return thread
    }

    private func inbox() -> IncomingAttachments { IncomingAttachments(stagingRoot: root) }

    @Test func aScreenshotArrivesAsOneImageFileNamedScreenshot() throws {
        let inbox = inbox()
        let bytes = try png()
        let outcome = inbox.receiveScreenshot(bytes, thread: currentThread, isRunning: false, startNewChat: { Issue.record("no new chat"); return true })
        #expect(outcome == .queued)
        let files = inbox.take()
        #expect(files.map(\.lastPathComponent) == ["Screenshot.png"])
        #expect(try Data(contentsOf: files[0]) == bytes)
        #expect(inbox.take().isEmpty, "taking empties the inbox")
    }

    @Test func theFileGoesIntoTheDraftAsAReadyImageChip() throws {
        let inbox = inbox()
        _ = inbox.receiveScreenshot(try png(), thread: currentThread, isRunning: false, startNewChat: { true })
        let file = try #require(inbox.take().first)
        var draft = AttachmentDraft()
        let result = ProjectAttachmentStore.stage(from: file, originalName: file.lastPathComponent, into: root.appendingPathComponent("composer"))
        let chip = draft.add(name: file.lastPathComponent, result)
        #expect(chip.name == "Screenshot.png")
        #expect(chip.staged?.kind == .image)
        #expect(draft.readyFiles.count == 1)
    }

    @Test func aChatFrozenBeforeAttachmentsGetsANewChatFirst() throws {
        let inbox = inbox()
        var newChats = 0
        let outcome = inbox.receiveScreenshot(try png(), thread: preAttachmentThread, isRunning: false, startNewChat: { newChats += 1; return true })
        #expect(outcome == .queued)
        #expect(newChats == 1)
        #expect(inbox.take().count == 1)
    }

    @Test func aChatThatTakesAttachmentsKeepsItsChat() throws {
        var newChats = 0
        _ = inbox().receiveScreenshot(try png(), thread: currentThread, isRunning: false, startNewChat: { newChats += 1; return true })
        #expect(newChats == 0)
    }

    @Test func aRunningAgentStillGetsTheChipInItsDraft() throws {
        let inbox = inbox()
        let outcome = inbox.receiveScreenshot(try png(), thread: currentThread, isRunning: true, startNewChat: { Issue.record("no new chat"); return false })
        #expect(outcome == .queued)
        #expect(inbox.take().count == 1)
    }

    @Test func anOldChatThatIsRunningCannotBeReplacedSoNothingIsQueued() throws {
        let inbox = inbox()
        let outcome = inbox.receiveScreenshot(try png(), thread: preAttachmentThread, isRunning: true, startNewChat: { false })
        #expect(outcome == .chatBusy)
        #expect(inbox.take().isEmpty)
    }

    @Test func eachTapQueuesItsOwnFileAndTheStoreNumbersThem() throws {
        let inbox = inbox()
        for _ in 0..<2 { _ = inbox.receiveScreenshot(try png(), thread: currentThread, isRunning: false, startNewChat: { true }) }
        let files = inbox.take()
        #expect(files.count == 2)
        let staged = try files.map { try ProjectAttachmentStore.stage(from: $0, originalName: "Screenshot.png", into: root.appendingPathComponent("s")).get() }
        let store = ProjectAttachmentStore(directory: root.appendingPathComponent("Attachments"))
        #expect(try store.commit(staged).map(\.name) == ["Screenshot.png", "Screenshot-2.png"])
    }

    @Test func aFifthScreenshotChipIsRejectedByTheDraftCap() throws {
        var draft = AttachmentDraft()
        let inbox = inbox()
        for _ in 0..<5 { _ = inbox.receiveScreenshot(try png(), thread: currentThread, isRunning: false, startNewChat: { true }) }
        for file in inbox.take() {
            draft.add(name: file.lastPathComponent, ProjectAttachmentStore.stage(from: file, originalName: file.lastPathComponent, into: root.appendingPathComponent("c")))
        }
        #expect(draft.readyFiles.count == 4)
        #expect(draft.chips.last?.state == .rejected(.tooMany(4)))
    }
}
