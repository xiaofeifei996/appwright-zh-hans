import Foundation
import Testing
@testable import EditRunKit

@MainActor
@Suite struct GuestNotifyChannelTests {
    private let container = FileManager.default.temporaryDirectory.appendingPathComponent("notify-chan-\(UUID().uuidString)")
    private let runId = UUID().uuidString
    private let project = UUID()
    private let center = FakeGuestNotificationCenter()
    private var directory: URL { GuestCaptureLocation.directory(container: container, runId: runId) }

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    private func channel(alive: Bool = true) -> GuestNotifyChannel {
        GuestNotifyChannel(captureDirectory: directory, projectID: project,
                           scheduler: GuestNotificationScheduler(center: center), isAlive: { alive })
    }

    /// A clock that only moves when the channel sleeps; `onSleep` runs at each sleep (a late request arriving).
    @MainActor
    final class TestClock {
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var sleeps: [Duration] = []
        var onSleep: () throws -> Void = {}
        var now: ContinuousClock.Instant { start + elapsed }
    }

    private func orderedChannel(_ clock: TestClock) -> GuestNotifyChannel {
        GuestNotifyChannel(captureDirectory: directory, projectID: project,
                           scheduler: GuestNotificationScheduler(center: center), isAlive: { true },
                           now: { clock.now },
                           sleep: { duration in clock.sleeps.append(duration); clock.elapsed += duration; try? clock.onSleep() })
    }

    private func addRequest(_ id: String, seq: Int) -> String {
        #"{"v":1,"seq":\#(seq),"op":"add","id":"\#(id)","title":"T","trigger":{"interval":5,"repeats":false},"unsupported":[]}"#
    }

    private func removeAllRequest(seq: Int) -> String { #"{"v":1,"seq":\#(seq),"op":"removeAll"}"# }

    /// Tokens whose folder order is the reverse of the order they're listed in.
    private let reversedTokens = ["FFFFFFFF-0000-0000-0000-000000000000", "88888888-0000-0000-0000-000000000000",
                                  "00000000-0000-0000-0000-000000000000"]

    @discardableResult
    private func request(_ json: String, token: String = UUID().uuidString) throws -> String {
        try Data(json.utf8).write(to: directory.appendingPathComponent("notify-\(token).json"))
        return token
    }

    private func reply(_ token: String) throws -> [String: Any]? {
        let data = try Data(contentsOf: directory.appendingPathComponent("notify-\(token).reply"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func exists(_ name: String) -> Bool {
        var info = stat()
        return lstat(directory.appendingPathComponent(name).path, &info) == 0
    }

    private let add = #"{"v":1,"op":"add","id":"water","title":"Drink","trigger":{"interval":5,"repeats":false},"unsupported":[]}"#

    @Test func aValidAddIsScheduledAndAnsweredOK() async throws {
        center.status = .authorized
        let token = try request(add)
        await channel().scan()
        #expect(try reply(token)?["ok"] as? Bool == true)
        #expect(center.added.map(\.identifier) == [GuestNotificationID.make(projectID: project, id: "water")])
        #expect(!exists("notify-\(token).json"))
    }

    @Test func anUnsupportedRequestIsAnsweredWithAnErrorAndNothingIsScheduled() async throws {
        let token = try request(String(decoding: try GuestNotifyFixtures.data("unsupported-attachments"), as: UTF8.self))
        await channel().scan()
        #expect(try reply(token)?["ok"] as? Bool == false)
        #expect((try reply(token)?["error"] as? String)?.contains("Attachments") == true)
        #expect(center.added.isEmpty)
    }

    @Test func anOversizedRequestIsAnsweredWithAnError() async throws {
        let token = try request(String(repeating: " ", count: GuestNotifyLimits.maxRequestBytes) + add)
        await channel().scan()
        #expect(try reply(token)?["error"] as? String == GuestNotifyError.tooLarge.message)
        #expect(center.added.isEmpty)
        #expect(!exists("notify-\(token).json"))
    }

    @Test func requestsAreServedInSequenceOrderNotFolderOrder() async throws {
        center.status = .authorized
        try request(addRequest("water", seq: 1), token: reversedTokens[0])
        try request(removeAllRequest(seq: 2), token: reversedTokens[1])
        try request(addRequest("tea", seq: 3), token: reversedTokens[2])
        await orderedChannel(TestClock()).scan()
        #expect(Set(center.pendingByID.keys) == [GuestNotificationID.make(projectID: project, id: "tea")])
        for token in reversedTokens { #expect(try reply(token)?["ok"] as? Bool == true) }
    }

    @Test func aRequestWaitsForAMissingPredecessorThatArrivesWithinTheGrace() async throws {
        center.status = .authorized
        let clock = TestClock()
        let removeAll = try request(removeAllRequest(seq: 2))
        var removeAllAnsweredEarly = false
        var add = ""
        clock.onSleep = { [self] in
            removeAllAnsweredEarly = exists("notify-\(removeAll).reply")
            if add.isEmpty { add = try request(addRequest("water", seq: 1)) }
        }
        await orderedChannel(clock).scan()
        #expect(!removeAllAnsweredEarly)
        #expect(try reply(add)?["ok"] as? Bool == true)
        #expect(try reply(removeAll)?["ok"] as? Bool == true)
        #expect(center.added.count == 1 && center.pendingByID.isEmpty)
    }

    @Test func aMissingPredecessorIsGivenUpOnAfterTheGraceAndServedWhenItComesLate() async throws {
        center.status = .authorized
        let clock = TestClock()
        let channel = orderedChannel(clock)
        let add = try request(addRequest("water", seq: 2))
        await channel.scan()
        #expect(try reply(add)?["ok"] as? Bool == true)
        #expect(clock.elapsed == GuestNotifyChannel.orderingGrace)
        let late = try request(removeAllRequest(seq: 1))
        await channel.scan()
        #expect(try reply(late)?["ok"] as? Bool == true)
        #expect(center.pendingByID.isEmpty)
    }

    @Test func aSymlinkedRequestIsIgnored() async throws {
        let outside = container.appendingPathComponent("outside.json")
        try Data(add.utf8).write(to: outside)
        let token = UUID().uuidString
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("notify-\(token).json"), withDestinationURL: outside)
        await channel().scan()
        #expect(!exists("notify-\(token).reply"))
        #expect(center.added.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func aReplyPlantedBeforeTheRequestIsLeftAloneAndTheRequestDropped() async throws {
        let token = try request(add)
        try Data("planted".utf8).write(to: directory.appendingPathComponent("notify-\(token).reply"))
        await channel().scan()
        #expect(try Data(contentsOf: directory.appendingPathComponent("notify-\(token).reply")) == Data("planted".utf8))
        #expect(center.added.isEmpty)
        #expect(!exists("notify-\(token).json"))
    }

    @Test func malformedNamesAreIgnored() async throws {
        for name in ["notify-nope.json", "notify-\(UUID().uuidString.lowercased()).json", "notify-\(UUID().uuidString).json.tmp",
                     ".notify-\(UUID().uuidString).json.tmp", "xnotify-\(UUID().uuidString).json"] {
            try Data(add.utf8).write(to: directory.appendingPathComponent(name))
        }
        await channel().scan()
        #expect(center.added.isEmpty)
        let replies = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".reply") }
        #expect(replies.isEmpty)
    }

    @Test func theSameTokenIsNeverHandledTwice() async throws {
        let channel = channel()
        let token = try request(add)
        await channel.scan()
        try FileManager.default.removeItem(at: directory.appendingPathComponent("notify-\(token).reply"))
        try request(add, token: token)
        await channel.scan()
        #expect(center.added.count == 1)
        #expect(!exists("notify-\(token).reply"))
    }

    @Test func aScanHandlesAtMostSixtyFourRequests() async throws {
        let remove = #"{"v":1,"op":"removeAll"}"#
        for _ in 0..<70 { try request(remove) }
        let channel = channel()
        await channel.scan()
        let replies = { try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".reply") }.count }
        #expect(try replies() == GuestNotifyChannel.maxPerScan)
        await channel.scan()
        #expect(try replies() == 70)
    }

    @Test func aGoneGuestIsntServed() async throws {
        let token = try request(add)
        await channel(alive: false).scan()
        #expect(!exists("notify-\(token).reply"))
        #expect(center.added.isEmpty)
    }

    @Test func requestsAreScopedToTheChannelsProject() async throws {
        let other = UUID()
        center.seed(GuestNotificationID.make(projectID: other, id: "water"))
        try request(#"{"v":1,"op":"removeAll"}"#)
        await channel().scan()
        #expect(center.pendingByID.keys.contains(GuestNotificationID.make(projectID: other, id: "water")))
    }
}
