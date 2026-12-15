import Foundation
import Testing
@testable import EditRunKit

@Suite struct FetchPlanTests {
    private let index: SDKIndex
    init() throws { index = try SDKIndex.decode(SDKFixture.indexBytes()) }

    @Test func mergesAdjacentChunks() {
        let plan = FetchPlan.make(index: index, journal: InstallJournal())
        #expect(plan.count == index.runs.count)
        #expect(plan.count < index.chunks.count, "the fixture should have runs of several chunks")
        for (request, run) in zip(plan, index.runs) {
            #expect(request.chunks == run.chunks)
            #expect(request.byteRange == run.byteRange)
            #expect(request.files == run.files)
        }
    }

    @Test func splitsAtGaps() {
        let plan = FetchPlan.make(index: index, journal: InstallJournal())
        #expect(plan.count >= 2)
        for (a, b) in zip(plan, plan.dropFirst()) {
            #expect(a.chunks.last!.i + 1 < b.chunks.first!.i)
            #expect(a.byteRange.upperBound < b.byteRange.lowerBound)
        }
        let requested = Set(plan.flatMap { $0.chunks.map(\.i) })
        #expect(requested == Set(index.chunks.map(\.i)))
    }

    @Test func dropsRunsWhoseFilesAreAllDone() {
        let first = index.runs[0]
        let journal = InstallJournal(completed: Set(first.files.map(\.path)))
        let plan = FetchPlan.make(index: index, journal: journal)
        #expect(plan.count == index.runs.count - 1)
        #expect(!plan.contains { $0.chunks.contains(first.chunks[0]) })
    }

    @Test func resumesFromFirstIncompleteEntryChunk() throws {
        let run = try #require(index.runs.first { Set($0.files.compactMap(\.chunk)).count >= 3 })
        let firstChunks = Array(Set(run.files.compactMap(\.chunk)).sorted().prefix(2))
        let done = run.files.filter { firstChunks.contains($0.chunk!) }
        let pending = run.files.filter { !firstChunks.contains($0.chunk!) }
        let plan = FetchPlan.make(index: index, journal: InstallJournal(completed: Set(done.map(\.path))))
        let request = try #require(plan.first { $0.files.contains(pending[0]) })
        #expect(request.chunks.first!.i == pending[0].chunk)
        #expect(request.byteRange.lowerBound == request.chunks.first!.off)
        #expect(request.files == pending)
    }

    @Test func stopsAtTheLastChunkAPendingFileNeeds() throws {
        let run = try #require(index.runs.first { $0.files.count >= 2 && $0.chunks.count >= 3 })
        let last = run.files.last!
        let plan = FetchPlan.make(index: index, journal: InstallJournal(completed: [last.path]))
        let request = try #require(plan.first { $0.chunks.first == run.chunks.first })
        let end = run.files.dropLast().compactMap { index.dataEnd(of: $0) }.max()!
        #expect(request.chunks.last!.uoff < end)
        #expect(request.chunks.last!.uoff + request.chunks.last!.ulen >= end)
    }

    @Test func journalRoundTripsAndOnlyGrows() throws {
        let journal = InstallJournal().adding("a").adding("b")
        let decoded = try JSONDecoder().decode(InstallJournal.self, from: JSONEncoder().encode(journal))
        #expect(decoded == journal)
        #expect(decoded.completed == ["a", "b"])
    }
}
