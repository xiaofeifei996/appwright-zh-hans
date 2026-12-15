import Testing
@testable import EditRunKit

private func expanded(id: String = "s1", images: Int = 1, screen: String? = "Screen (393×852 pt):\nText \"Hi\" 0,0,1,1") -> ContentBlock {
    var parts: [JSONValue] = [.object(["type": .string("text"), "text": .string("outcome: running")])]
    if let screen { parts.append(.object(["type": .string("text"), "text": .string(screen)])) }
    parts += (0..<images).map { _ in .object(["type": .string("image"), "source": .object([:])]) }
    return .opaque(.object(["type": .string("tool_result"), "tool_use_id": .string(id), "content": .array(parts)]))
}
private func request(_ blocks: ContentBlock...) -> [AgentMessage] { [AgentMessage(role: .user, content: blocks)] }

@Suite struct AgentE2EScreenshotEvidenceTests {
    private let record = ScreenshotRecord(runId: "app-run-1", bytes: 100, blank: false)

    @Test func inspectCountsTheImageBlocksAndFindsTheScreenText() {
        let found = AgentE2EScreenshotEvidence.inspect(requests: [request(.text("hi")), request(expanded())], toolUseID: "s1", records: [record])
        #expect(found == AgentE2EScreenshotEvidence(imageBlocks: 1, hasScreenText: true, records: [record]))
        #expect(found.reasons.isEmpty)
    }

    @Test func aResultThatNeverReachedTheBackendCountsZeroImages() {
        let found = AgentE2EScreenshotEvidence.inspect(requests: [request(.text("hi"))], toolUseID: "s1", records: [record])
        #expect(found.imageBlocks == 0 && !found.hasScreenText)
        #expect(found.reasons.contains { $0.contains("image block") })
    }

    @Test func aToolResultOfAnotherCallIsIgnored() {
        let found = AgentE2EScreenshotEvidence.inspect(requests: [request(expanded(id: "other"))], toolUseID: "s1", records: [record])
        #expect(found.imageBlocks == 0)
    }

    @Test func twoImagesOrNoScreenTextFail() {
        let two = AgentE2EScreenshotEvidence.inspect(requests: [request(expanded(images: 2))], toolUseID: "s1", records: [record])
        #expect(two.reasons.contains { $0.contains("2 image blocks") })
        let none = AgentE2EScreenshotEvidence.inspect(requests: [request(expanded(screen: nil))], toolUseID: "s1", records: [record])
        #expect(none.reasons.contains { $0.contains("Screen (") })
    }

    @Test func theRunRecordMustHoldExactlyOneNonBlankScreenshot() {
        let blank = ScreenshotRecord(runId: "app-run-1", bytes: 1, blank: true)
        for records in [nil, [], [record, record], [blank]] as [[ScreenshotRecord]?] {
            let found = AgentE2EScreenshotEvidence.inspect(requests: [request(expanded())], toolUseID: "s1", records: records)
            #expect(found.reasons.contains { $0.contains("agent.json") }, "\(String(describing: records))")
        }
    }
}
