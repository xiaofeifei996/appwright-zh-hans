import Testing
import Foundation
@testable import EditRunKit

private func tempFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("MetaTests-\(UUID().uuidString)/meta.json")
}

private func request(_ index: Int, start: TimeInterval, wall: Double) -> AgentRequestSummary {
    AgentRequestSummary(index: index, prompt: "p\(index)", firstMessageIndex: index * 2, outcome: "done", outcomeDetail: nil,
                        usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
                        startedAt: Date(timeIntervalSince1970: start), wallTimeSeconds: wall)
}

@Suite struct AgentChatMetaTests {
    @Test func roundTripsThroughDisk() throws {
        let url = tempFile()
        let meta = AgentChatMeta(id: UUID(), title: "Fix Login", titleSource: .model,
                                 createdAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 200), requestCount: 3)
        try meta.write(to: url)
        #expect(AgentChatMeta.read(url) == meta)
    }

    @Test func missingFileReadsAsNil() {
        #expect(AgentChatMeta.read(tempFile()) == nil)
    }

    @Test func corruptFileReadsAsNil() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        #expect(AgentChatMeta.read(url) == nil)
    }

    @Test func unknownTitleSourceReadsAsNil() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"id":"\#(UUID().uuidString)","titleSource":"oracle","createdAt":0,"updatedAt":0,"requestCount":1}"#
        try Data(json.utf8).write(to: url)
        #expect(AgentChatMeta.read(url) == nil)
    }

    @Test func derivedUsesRequestTimesAndCount() {
        var thread = AgentThread.new(model: "m")
        thread.requests = [request(0, start: 1_000, wall: 5), request(1, start: 2_000, wall: 30)]
        let meta = AgentChatMeta.derived(from: thread, id: UUID(), keeping: nil)
        #expect(meta.createdAt == Date(timeIntervalSince1970: 1_000))
        #expect(meta.updatedAt == Date(timeIntervalSince1970: 2_030))
        #expect(meta.requestCount == 2)
        #expect(meta.title == nil)
    }

    @Test func derivedKeepsAnExistingTitleAndID() {
        var thread = AgentThread.new(model: "m")
        thread.requests = [request(0, start: 1_000, wall: 5)]
        let old = AgentChatMeta(id: UUID(), title: "Mine", titleSource: .user,
                                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1), requestCount: 0)
        let meta = AgentChatMeta.derived(from: thread, id: old.id, keeping: old)
        #expect(meta.title == "Mine")
        #expect(meta.titleSource == .user)
        #expect(meta.id == old.id)
        #expect(meta.requestCount == 1)
    }

    @Test func emptyChatDerivesFromClockFallback() {
        let now = Date(timeIntervalSince1970: 9)
        let meta = AgentChatMeta.derived(from: .new(model: "m"), id: UUID(), keeping: nil, now: now)
        #expect(meta.createdAt == now)
        #expect(meta.requestCount == 0)
    }
}
