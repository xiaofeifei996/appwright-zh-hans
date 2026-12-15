import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentLogEntryCodingTests {
    private func roundTrip(_ kind: AgentLogEntry.Kind) throws -> AgentLogEntry.Kind {
        let data = try JSONEncoder().encode(AgentLogEntry(id: 0, kind: kind))
        return try JSONDecoder().decode(AgentLogEntry.self, from: data).kind
    }

    @Test func lineCountsAndErrorsSurviveARoundTrip() throws {
        let errors = [AgentBuildError(file: "A.swift", line: 3, column: 7, message: "bad"),
                      AgentBuildError(file: nil, line: 0, column: 0, message: "link")]
        #expect(try roundTrip(.fileWritten(name: "A.swift", bytes: 9, linesAdded: 4, linesRemoved: 1))
                == .fileWritten(name: "A.swift", bytes: 9, linesAdded: 4, linesRemoved: 1))
        #expect(try roundTrip(.assetWritten(name: "d.json", bytes: 9, linesAdded: 2, linesRemoved: 0))
                == .assetWritten(name: "d.json", bytes: 9, linesAdded: 2, linesRemoved: 0))
        #expect(try roundTrip(.build(succeeded: false, errorCount: 2, errors: errors))
                == .build(succeeded: false, errorCount: 2, errors: errors))
    }

    @Test func anOldThreadWithoutTheNewKeysDecodesWithNilValues() throws {
        let url = try #require(Bundle.module.url(forResource: "thread-before-live-progress", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        let thread = try AgentThreadCodec.decode(Data(contentsOf: url))
        #expect(thread.requests[0].log.map(\.kind) == [
            .fileWritten(name: "A.swift", bytes: 120, linesAdded: nil, linesRemoved: nil),
            .assetWritten(name: "data.json", bytes: 42, linesAdded: nil, linesRemoved: nil),
            .build(succeeded: false, errorCount: 2, errors: nil),
            .build(succeeded: true, errorCount: 0, errors: nil),
        ])
    }

    @Test func nilValuesAreNotWrittenSoAnUnchangedLogKeepsItsOldShape() throws {
        let data = try JSONEncoder().encode(AgentLogEntry(id: 0, kind: .fileWritten(name: "A.swift", bytes: 9)))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("linesAdded") && !text.contains("linesRemoved"))
    }
}
