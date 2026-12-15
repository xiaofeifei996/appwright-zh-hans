import Foundation
import Testing
@testable import EditRunKit

private struct FakeShotStore: ScreenshotStore {
    var files: [String: Data]
    func read(_ ref: ScreenshotRef) -> Data? { files[ref.file] }
}

@Suite struct ScreenshotExpanderTests {
    private let jpeg = Data("JPEGBYTES".utf8)
    private let ref = ScreenshotRef(run: "app-run-3", file: "ts-agent-Foo/app-run-3/shot.jpg", bytes: 9, width: 4, height: 3,
                                    screen: "Screen (393×852 pt):\nText \"Hi\" 0,0,10,10")

    private func message(_ block: ContentBlock) -> [AgentMessage] { [AgentMessage(role: .user, content: [block])] }
    private func result(_ shot: ScreenshotRef?, text: String = "outcome: running") -> ContentBlock {
        .toolResult(toolUseID: "toolu_1", text: text, isError: false, screenshots: shot.map { [$0] } ?? [])
    }

    @Test func aResultBecomesTheTextTheScreenAndTheImageInThatOrder() throws {
        let expander = ScreenshotExpander(store: FakeShotStore(files: [ref.file: jpeg]))
        let block = try #require(expander.expand(message(result(ref))).first?.content.first)
        let expected: JSONValue = .object([
            "type": .string("tool_result"), "tool_use_id": .string("toolu_1"),
            "content": .array([
                .object(["type": .string("text"), "text": .string("outcome: running")]),
                .object(["type": .string("text"), "text": .string(ref.screen!)]),
                .object(["type": .string("image"),
                         "source": .object(["type": .string("base64"), "media_type": .string("image/jpeg"),
                                            "data": .string(jpeg.base64EncodedString())])]),
            ]),
            "is_error": .bool(false),
        ])
        #expect(block == .opaque(expected))
    }

    @Test func withoutImageSupportTheResultKeepsTheScreenTextAndSaysNoImageWasAttached() throws {
        let expander = ScreenshotExpander(store: FakeShotStore(files: [ref.file: jpeg]))
        let block = try #require(expander.expand(message(result(ref)), supportsImages: false).first?.content.first)
        guard case .toolResult("toolu_1", let text, false, nil, let shots) = block else { Issue.record("shape: \(block)"); return }
        #expect(shots.isEmpty)
        #expect(text.hasPrefix("outcome: running"))
        #expect(text.contains(ref.screen!))
        #expect(text.contains(ScreenshotExpander.noImageNote))
    }

    @Test func aResultWithoutAScreenSummaryHasOnlyTextAndImage() throws {
        let bare = ScreenshotRef(run: ref.run, file: ref.file, bytes: 9, width: 4, height: 3, screen: nil)
        let expander = ScreenshotExpander(store: FakeShotStore(files: [ref.file: jpeg]))
        guard case .opaque(let json)? = expander.expand(message(result(bare))).first?.content.first,
              case .array(let parts)? = json["content"] else { Issue.record("shape"); return }
        #expect(parts.map { $0["type"]?.stringValue } == ["text", "image"])
    }

    @Test func aMissingFileBecomesPlainTextNamingTheRun() {
        let expander = ScreenshotExpander(store: FakeShotStore(files: [:]))
        let out = expander.expand(message(result(ref)))
        #expect(out == message(.toolResult(toolUseID: "toolu_1", text: "outcome: running\nScreenshot from app-run-3 is no longer available.",
                                           isError: false)))
    }

    @Test func stubbedResultsAndOtherBlocksAreLeftAlone() {
        let expander = ScreenshotExpander(store: FakeShotStore(files: [ref.file: jpeg]))
        let messages = message(result(nil, text: "outcome: running\n[stub]")) + message(.text("hi"))
        #expect(expander.expand(messages) == messages)
    }

    @Test func theSameBytesComeBackEveryTimeSoThePromptCacheHolds() throws {
        let expander = ScreenshotExpander(store: FakeShotStore(files: [ref.file: jpeg]))
        #expect(expander.expand(message(result(ref))) == expander.expand(message(result(ref))))
    }
}
