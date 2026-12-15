import Testing
import Foundation
@testable import EditRunKit

@Suite struct ExportSerializerTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        private var running = 0
        private(set) var maxConcurrent = 0
        func begin(_ name: String) { lock.lock(); events.append("start \(name)"); running += 1; maxConcurrent = max(maxConcurrent, running); lock.unlock() }
        func end(_ name: String) { lock.lock(); running -= 1; events.append("end \(name)"); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return events }
    }

    @Test func jobsNeverOverlapAndRunInSubmissionOrder() async throws {
        let serializer = ExportSerializer()
        let log = Log()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for name in ["a", "b", "c"] {
                // Submit in order: each add happens after the previous run() call has been queued.
                group.addTask { try await serializer.run { log.begin(name); usleep(20_000); log.end(name) } }
                try await Task.sleep(for: .milliseconds(15))
            }
            try await group.waitForAll()
        }
        #expect(log.maxConcurrent == 1)
        #expect(log.all == ["start a", "end a", "start b", "end b", "start c", "end c"])
    }

    @Test func aJobCancelledWhileWaitingNeverRuns() async throws {
        let serializer = ExportSerializer()
        let log = Log()
        let first = Task { try await serializer.run { log.begin("first"); usleep(150_000); log.end("first") } }
        try await Task.sleep(for: .milliseconds(30))
        let second = Task { try await serializer.run { log.begin("second"); log.end("second") } }
        try await Task.sleep(for: .milliseconds(30))
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        try await first.value
        #expect(log.all == ["start first", "end first"])
    }

    @Test func aFailingJobDoesNotBlockTheNext() async throws {
        struct Boom: Error {}
        let serializer = ExportSerializer()
        await #expect(throws: Boom.self) { try await serializer.run { throw Boom() } }
        let value = try await serializer.run { 42 }
        #expect(value == 42)
    }
}
